#if os(iOS)
import Nuke
import NukeUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

// Build 135: Podcast Discover and Library as artwork-led, red-and-black
// browsing pages. Data comes from the listener's own library and Apple's
// public top-podcast charts (`PodcastCharts`); nothing here is hard-coded or
// invented. Shelves are lazy; empty personal shelves are hidden.

// MARK: - Charts model

/// Discover's chart state. Loads only what is on screen: the overall chart
/// when Discover appears, a category's chart when the listener picks it, and a
/// longer list only for See All.
@MainActor @Observable
final class KyroPodcastChartsModel {
    static let rowLimit = 25
    static let fullLimit = 100

    private(set) var top: PodcastChart?
    private(set) var byCategory: [PodcastCategory: PodcastChart] = [:]
    private(set) var loadingTop = false
    private(set) var loadingCategory: PodcastCategory?
    private(set) var failed = false
    var category: PodcastCategory?
    /// Build 142: Apple's Trending Episodes and network artwork.
    private(set) var trending: [PodcastTrendingEpisode] = []
    private(set) var networkArtwork: [String: URL] = [:]
    private(set) var spotlight: [PodcastChartEntry] = []

    @ObservationIgnored private let charts: PodcastCharts
    /// The discovery storefront (Build 142: chosen in Discover, default device region).
    private(set) var country: String

    init(charts: PodcastCharts = .shared, country: String = Locale.current.region?.identifier ?? "US") {
        self.charts = charts
        self.country = PodcastChartFeed.storefront(country)
    }

    /// A region change drops every region-specific result; cached copies for
    /// the new storefront appear first, then fresh ones load.
    func setCountry(_ code: String) {
        let code = PodcastChartFeed.storefront(code)
        guard code != country else { return }
        country = code
        top = nil
        byCategory = [:]
        trending = []
        spotlight = []
        failed = false
    }

    func loadTrending() async {
        let country = country
        if trending.isEmpty, let cached = await charts.cachedTrending(country: country, limit: 25) { trending = cached }
        if let fresh = try? await charts.trending(country: country, limit: 25), !Task.isCancelled, country == self.country {
            trending = fresh
        }
    }

    func loadNetworkArtwork() async {
        if networkArtwork.isEmpty, let cached = await charts.cachedNetworkArtwork() { networkArtwork = cached }
        if let fresh = try? await charts.networkArtwork(), !Task.isCancelled { networkArtwork = fresh }
    }

    func loadSpotlight(_ collection: PodcastCollection) async {
        let country = country
        if spotlight.isEmpty, let cached = await charts.cachedCollection(collection, country: country) { spotlight = cached }
        if let fresh = try? await charts.collection(collection, country: country), !Task.isCancelled, country == self.country {
            spotlight = fresh
        }
    }

    func subscriberShows() async throws -> [PodcastChartEntry] {
        try await charts.subscriberShows(country: country, limit: Self.fullLimit)
    }

    func loadTop() async {
        if top == nil { top = await charts.cached(category: nil, limit: Self.rowLimit, country: country) }
        loadingTop = top == nil
        defer { loadingTop = false }
        do {
            let country = country
            let chart = try await charts.chart(category: nil, limit: Self.rowLimit, country: country)
            if !Task.isCancelled, country == self.country { top = chart; failed = false }
        } catch {
            if !Task.isCancelled, top == nil { failed = true }
        }
    }

    func loadCategory(_ category: PodcastCategory) async {
        if byCategory[category] == nil,
           let cached = await charts.cached(category: category, limit: Self.rowLimit, country: country) {
            byCategory[category] = cached
        }
        loadingCategory = byCategory[category] == nil ? category : nil
        defer { if loadingCategory == category { loadingCategory = nil } }
        let country = country
        if let chart = try? await charts.chart(category: category, limit: Self.rowLimit, country: country), !Task.isCancelled,
           country == self.country {
            byCategory[category] = chart
        }
    }

    func full(_ category: PodcastCategory?) async throws -> PodcastChart {
        try await charts.chart(category: category, limit: Self.fullLimit, country: country)
    }

}

private extension PodcastChartEntry {
    var openingRequest: PodcastShowOpeningRequest {
        .init(title: title, artwork: artwork, feed: nil, appleID: appleID, fromDirectory: true)
    }
}

// MARK: - Shared pieces

enum KyroPodcastPalette {
    static let accent = KyroModernStyle.crimson
    static let chip = Color.white.opacity(0.06)
    static let chipStroke = Color.white.opacity(0.14)
}

struct KyroAudioShelfHeader: View {
    let title: String
    var caption: String?
    var seeAll: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                if let caption { Text(caption).font(.caption).foregroundStyle(KyroSignature.secondary) }
            }
            Spacer()
            if let seeAll {
                Button(action: seeAll) {
                    HStack(spacing: 3) { Text("See All"); Image(systemName: "chevron.right") }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KyroSignature.secondary)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See All \(title)")
            }
        }
        .padding(.horizontal, 20)
    }
}

private typealias KyroPodcastShelfHeader = KyroAudioShelfHeader

struct KyroAudioArtworkTile<Artwork: View>: View {
    let title: String
    let subtitle: String
    let size: CGFloat
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            artwork()
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true)
            if !subtitle.isEmpty {
                Text(subtitle).font(.caption).foregroundStyle(KyroSignature.secondary).lineLimit(1)
            }
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A square show tile for horizontal shelves and grids.
struct KyroPodcastShowTile: View {
    let title: String
    let subtitle: String
    let artwork: URL?
    var size: CGFloat = 140
    var badge: Bool = false
    var busy: Bool = false

    var body: some View {
        KyroAudioArtworkTile(title: title, subtitle: subtitle, size: size) {
            KyroPodcastArtwork(url: artwork, size: size, decodeSize: 280)
                .overlay(alignment: .topTrailing) {
                    if badge {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, KyroPodcastPalette.accent)
                            .padding(6)
                            .accessibilityLabel("Subscribed")
                    }
                }
                .overlay { if busy { ProgressView().tint(.white).padding(10).background(.black.opacity(0.5), in: Circle()) } }
                .shadow(color: .black.opacity(0.4), radius: 8, y: 5)
        }
    }
}

/// Listening status, date, length, saved and download state, in one line.
private struct KyroEpisodeMeta: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        HStack(spacing: 5) {
            KyroPodcastStatusBadge(entry: entry)
            if let date = entry.episode.published { Text(date, format: .dateTime.month(.abbreviated).day()) }
            if let duration = entry.episode.duration, duration > 0 {
                Text("·"); Text(KyroModernStyle.time(duration))
            }
            // Build 139: saved and downloaded at a glance.
            if library.saved.contains(entry.id) {
                Image(systemName: "bookmark.fill").foregroundStyle(KyroPodcastPalette.accent).accessibilityLabel("Saved")
            }
            if KyroPodcastDownloads.shared.hasDownload(entry) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(KyroSignature.secondary).accessibilityLabel("Downloaded")
            }
        }
        .font(.caption)
        .foregroundStyle(KyroModernStyle.tertiary)
    }
}

/// A latest-episode card. Build 143: the body opens episode details; only
/// the Play button starts audio.
struct KyroPodcastEpisodeCard: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        HStack(spacing: 8) {
            KyroPodcastEpisodeLink(entry: entry) {
                HStack(spacing: 12) {
                    KyroPodcastArtwork(url: entry.artwork, size: 64, decodeSize: 128)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        KyroEpisodeMeta(entry: entry)
                        KyroPodcastStatusProgress(entry: entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            KyroPodcastDownloadButton(entry: entry)
            KyroPodcastPlayButton(entry: entry)
        }
        .padding(12)
        .background(KyroModernStyle.card(cornerRadius: 16))
        .contextMenu { KyroPodcastEpisodeMenuItems(entry: entry) }
    }
}

/// The same actions as an episode row's menu.
struct KyroPodcastEpisodeMenuItems: View {
    let entry: PodcastEntry
    private let player = KyroPodcastPlayer.shared
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        Button("Play", systemImage: "play.fill") { player.play(entry) }
        KyroPodcastQueueMenuItems(entry: entry)
        Button(library.saved.contains(entry.id) ? "Unsave Episode" : "Save Episode", systemImage: "bookmark") { library.toggleSaved(entry) }
        Button(library.progress[entry.id]?.played == true ? "Mark Unplayed" : "Mark Played", systemImage: "checkmark.circle") {
            library.mark(entry, played: library.progress[entry.id]?.played != true)
        }
        if downloads.hasDownload(entry) {
            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove(entry) }
        }
    }
}

// MARK: - Discover

struct KyroPodcastDiscoverHome: View {
    @Bindable var discovery: KyroPodcastDiscoveryState
    let charts: KyroPodcastChartsModel
    let showLibrary: () -> Void
    var showLatest: () -> Void = {}
    var focusSearch: Binding<Bool> = .constant(false)
    let openSettings: () -> Void
    let openFeedEntry: () -> Void
    @FocusState private var searchFocused: Bool
    @State private var fullChart: KyroPodcastFullChart.Selection?
    @State private var recommendations: PodcastRecommendationResult?
    @State private var recommendationShelf: PodcastDiscoverSection?
    @Environment(\.scenePhase) private var scenePhase
    private let library = KyroPodcastLibrary.shared
    private let region = PodcastRegionStore.shared
    private let quick = KyroPodcastQuickSubscribe.shared
    private let automation = KyroPodcastAutomation.shared
    private let recommendationControls = KyroPodcastRecommendationControls.shared

    private struct RecommendationLoad: Equatable {
        let region: String
        let sections: Set<PodcastDiscoverSection>
        let shows: [String]
        /// Build 153: re-rank once restored subscriptions gain their categories.
        let categorized: Int
        let revision: Int
        let dismissed: Set<String>
        let active: Bool
    }

    /// Build 153: the last ranked result survives switching between Discover,
    /// Library and Up Next, so shelves do not blank and rebuild.
    private var shownRecommendations: PodcastRecommendationResult? {
        recommendations ?? recommendationControls.latest(for: region.storefront)
    }

    private var recommendationLoad: RecommendationLoad {
        .init(region: region.storefront,
              sections: PodcastRecommendationService.sections(enabled: automation.personalizedDiscover && !discovery.isShowingResults,
                                                               visible: automation.discover.visible),
              shows: library.shows.map(\.id),
              categorized: library.shows.reduce(0) { $0 + (($1.categories ?? []).isEmpty ? 0 : 1) },
              revision: recommendationControls.revision,
              dismissed: recommendationControls.dismissed, active: scenePhase == .active)
    }

    private var needsTopChart: Bool {
        automation.discover.isVisible(.featured) || automation.discover.isVisible(.popular)
    }

    @ViewBuilder
    private func discoverSection(_ section: PodcastDiscoverSection) -> some View {
        switch section {
        case .featured: featured
        case .categories:
            categories
            if let category = charts.category { categoryShelf(category) }
        case .continueListening: continueListening
        case .newReleases: newEpisodes
        case .trending: trending
        case .popular: popular
        case .networks: networks
        case .collections: collections
        case .spotlight: spotlight
        case .subscriptions: subscriptions
        case .latest: latest
        case .recommended, .becauseYouListen, .favoriteNetworks, .discoverNew, .favoriteCategories:
            if automation.personalizedDiscover { personalizedShelf(section) }
        }
    }
    private let spotlightCollection = PodcastCollections.spotlight()

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
            header
            if discovery.isShowingResults {
                searchResults
            } else {
                // Build 144: the listener's order; hidden sections are never built,
                // so they load nothing.
                ForEach(automation.discover.visible) { section in
                    discoverSection(section)
                }
                if needsTopChart && charts.failed && charts.top == nil {
                    Text("Apple Podcasts charts are unavailable right now. Search by title or add a public RSS feed.")
                        .font(.footnote).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
                }
                regionFooter
            }
        }
        .padding(.bottom, 24)
        .task(id: recommendationLoad) {
            let load = recommendationLoad
            guard !load.sections.isEmpty, load.active else { return }
            recommendationControls.loadIfNeeded()
            if recommendations == nil { recommendations = recommendationControls.latest(for: load.region) }
            var input = PodcastRecommendationInput(shows: library.shows, history: library.history)
            if let ranked = try? await PodcastRecommendationService.shared.recommendations(
                country: load.region, input: input, active: load.sections,
                dismissed: recommendationControls.dismissed, revision: load.revision,
                allowCatalogueRefresh: false), !Task.isCancelled,
               ranked.hasShelves || recommendations == nil {
                recommendations = ranked
                recommendationControls.remember(ranked, region: load.region)
            }
            // Cached feeds only. Categories can arrive after the first shelves.
            await library.restoreAll()
            guard !Task.isCancelled else { return }
            input = PodcastRecommendationInput(shows: library.shows, history: library.history)
            do {
                let result = try await PodcastRecommendationService.shared.recommendations(
                    country: load.region, input: input, active: load.sections,
                    dismissed: recommendationControls.dismissed, revision: load.revision,
                    allowCatalogueRefresh: true)
                let missing = result.offline || result.candidatesUnavailable
                if !Task.isCancelled, result.hasShelves || recommendations == nil || !missing {
                    recommendations = result
                    recommendationControls.remember(result, region: load.region)
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, shownRecommendations == nil { recommendations = .init(offline: true) }
            }
        }
        .onChange(of: region.storefront) { _, storefront in
            recommendations = recommendationControls.latest(for: storefront)
        }
        .navigationDestination(item: $recommendationShelf) { section in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 14)], spacing: 18) {
                    ForEach(shownRecommendations?.shelves[section] ?? []) { recommendationTile($0) }
                }
                .padding(20)
            }
            .navigationTitle(section.title)
        }
        .task(id: "\(region.storefront)|\(needsTopChart)") {
            charts.setCountry(region.storefront)
            // Build 144: only when Featured or Popular is shown.
            if needsTopChart { await charts.loadTop() }
        }
        .alert("Subscription", isPresented: Binding(get: { quick.message != nil }, set: { if !$0 { quick.message = nil } })) {
            Button("OK", role: .cancel) { quick.message = nil }
        } message: { Text(quick.message ?? "") }
        .task(id: "\(charts.category?.rawValue ?? "")-\(region.storefront)") {
            if let category = charts.category { await charts.loadCategory(category) }
        }
        .task(id: focusSearch.wrappedValue) {
            guard focusSearch.wrappedValue else { return }
            try? await Task.sleep(for: .milliseconds(250))
            searchFocused = true
            focusSearch.wrappedValue = false
        }
        .task(id: discovery.query) {
            // Debounced: typing pauses before Apple is asked, and each keystroke cancels the last wait.
            let term = discovery.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 3 else { return }
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            discovery.submit()
        }
        .navigationDestination(item: $fullChart) { selection in
            KyroPodcastFullChart(selection: selection, charts: charts)
        }
    }

    // MARK: Header and search

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                KyroAudioSearchField(hasText: !discovery.query.isEmpty, clear: discovery.clearSearch) {
                    TextField("Search podcasts or creators", text: $discovery.query)
                        .submitLabel(.search)
                        .focused($searchFocused)
                        .onSubmit { searchFocused = false; discovery.submit() }
                        .autocorrectionDisabled()
                }
            }
            if let problem = discovery.problem {
                Text(problem).font(.footnote).foregroundStyle(KyroModernStyle.secondary)
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 12) {
            KyroPodcastShelfHeader(title: "Results", caption: "From Apple Podcasts search")
            if discovery.searching {
                ProgressView("Searching Apple Podcasts…").tint(.white).padding(.horizontal, 20)
            } else if discovery.submitted != nil, discovery.results.isEmpty, discovery.problem == nil {
                Text("No podcasts found. Try another title or creator, or add a feed address.")
                    .font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
            }
            LazyVStack(spacing: 10) {
                ForEach(discovery.results) { result in
                    Button {
                        searchFocused = false
                        discovery.open(result.opening)
                    } label: {
                        HStack(spacing: 12) {
                            KyroPodcastArtwork(url: result.artwork, size: 64, decodeSize: 128)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.title).font(.headline).lineLimit(2)
                                if !result.publisher.isEmpty {
                                    Text(result.publisher).font(.subheadline).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(KyroModernStyle.tertiary)
                        }
                        .padding(12)
                        .background(KyroModernStyle.card(cornerRadius: 16))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            Link("Search results from Apple Podcasts", destination: URL(string: "https://podcasts.apple.com/")!)
                .font(.caption).foregroundStyle(KyroModernStyle.tertiary).padding(.horizontal, 20)
        }
    }

    // MARK: Featured

    @ViewBuilder
    private var featured: some View {
        let entries = Array((charts.top?.entries ?? []).prefix(5))
        if !entries.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { rank, entry in
                        KyroPodcastFeatureCard(entry: entry, rank: rank + 1, busy: false) { open(entry) }
                            .overlay(alignment: .topTrailing) {
                                KyroPodcastSubscribeButton(request: entry.openingRequest).padding(6)
                            }
                            .containerRelativeFrame(.horizontal) { width, _ in max(260, width - 40) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        } else if charts.loadingTop {
            RoundedRectangle(cornerRadius: 22).fill(KyroPodcastPalette.chip).frame(height: 210)
                .overlay(ProgressView().tint(.white)).padding(.horizontal, 20)
        }
    }

    // MARK: Categories

    private var categories: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink { KyroPodcastGenreDirectory(charts: charts) } label: {
                KyroPodcastShelfHeader(title: "Browse by Category", caption: "Apple Podcasts genre charts")
                    .overlay(alignment: .trailing) {
                        HStack(spacing: 3) { Text("Show All"); Image(systemName: "chevron.right") }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(KyroSignature.secondary)
                            .padding(.trailing, 20)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show All Categories")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(PodcastCategory.allCases) { category in
                        let selected = charts.category == category
                        Button {
                            charts.category = selected ? nil : category
                        } label: {
                            KyroPodcastCategoryTile(category: category, selected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityHint(selected ? "Hides this category's chart" : "Shows this category's chart below")
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder
    private func categoryShelf(_ category: PodcastCategory) -> some View {
        let entries = charts.byCategory[category]?.entries ?? []
        VStack(alignment: .leading, spacing: 12) {
            KyroPodcastShelfHeader(title: "Top in \(category.title)", caption: "Apple Podcasts chart",
                                   seeAll: entries.isEmpty ? nil : { fullChart = .init(category: category) })
            if entries.isEmpty {
                if charts.loadingCategory == category {
                    ProgressView().tint(.white).padding(.horizontal, 20)
                } else {
                    Text("This chart is unavailable right now.").font(.subheadline)
                        .foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
                }
            } else {
                chartShelf(entries)
            }
        }
    }

    // MARK: Popular

    @ViewBuilder
    private var popular: some View {
        let entries = charts.top?.entries ?? []
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                KyroPodcastShelfHeader(title: "Popular in \(region.name)", caption: "Apple Podcasts Top Shows",
                                       seeAll: { fullChart = .init(category: nil) })
                KyroPodcastRankedColumns(items: entries.prefix(20).map(KyroPodcastRankedItem.init)) {
                    searchFocused = false
                    discovery.open($0.request)
                }
            }
        }
    }

    private func chartShelf(_ entries: [PodcastChartEntry]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(entries) { entry in
                    KyroPodcastSubscribableTile(request: entry.openingRequest, subtitle: entry.creator) { open(entry) }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func open(_ entry: PodcastChartEntry) {
        searchFocused = false
        discovery.open(entry.openingRequest)
    }

    // MARK: Personal shelves

    @ViewBuilder
    private func personalizedShelf(_ section: PodcastDiscoverSection) -> some View {
        let recommendations = shownRecommendations
        let entries = recommendations?.shelves[section] ?? []
        let categories = recommendations?.categories ?? []
        if section == .favoriteCategories, !categories.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                KyroPodcastShelfHeader(title: section.title)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(categories) { category in
                            Button(category.title) { fullChart = .init(category: category) }
                                .buttonStyle(.bordered).tint(KyroPodcastPalette.accent)
                        }
                    }
                    .padding(.horizontal, 20)
                }.scrollIndicators(.hidden)
            }
        } else if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                KyroPodcastShelfHeader(title: section.title,
                                       caption: section == .becauseYouListen ? recommendations?.sourceTitle.map { "Based on \($0)" } : nil,
                                       seeAll: entries.count > 8 ? { recommendationShelf = section } : nil)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(entries.prefix(8)) { recommendationTile($0) }
                    }
                    .padding(.horizontal, 20)
                }.scrollIndicators(.hidden)
            }
        } else if section == automation.discover.visible.first(where: \.personalized), library.shows.isEmpty,
                  library.history.isEmpty, recommendations != nil {
            // Build 153: empty personalized shelves are hidden. Only a listener
            // with no subscriptions or history gets a one-line hint.
            Text("Subscribe to a few shows and Kyro will suggest more like them.")
                .font(.footnote).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
        }
    }

    private func recommendationTile(_ item: PodcastRecommendation) -> some View {
        KyroPodcastSubscribableTile(request: item.candidate.opening, subtitle: item.reason) {
            discovery.open(item.candidate.opening)
        }
        .contextMenu {
            Button("Not Interested", systemImage: "hand.thumbsdown") { recommendationControls.dismiss(item.candidate) }
            Button("Refresh Recommendations", systemImage: "arrow.clockwise", action: recommendationControls.refresh)
        }
    }

    @ViewBuilder
    private var continueListening: some View {
        let entries = Array(library.continuing().prefix(12))
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                KyroPodcastShelfHeader(title: "Continue Listening")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(entries) { entry in KyroPodcastContinueCard(entry: entry) }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    @ViewBuilder
    private var subscriptions: some View {
        let shows = Array(library.shows.reversed().prefix(20))
        let newCounts = Dictionary(grouping: KyroPodcastEpisodePool.newEntries(), by: \.episode.showID).mapValues(\.count)
        if !shows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                KyroPodcastShelfHeader(title: "Subscriptions", seeAll: showLibrary)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(shows) { show in
                            NavigationLink { KyroPodcastShowView(initialShow: show, needsPageShelf: true) } label: {
                                KyroPodcastShowTile(title: show.title, subtitle: newCounts[show.id].map { "\($0) new" } ?? "",
                                                    artwork: show.artwork, size: 112, badge: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    /// Build 146: the same episodes as Library's New Releases (the newest
    /// releases, without listened ones), opening that page.
    @ViewBuilder
    private var newEpisodes: some View {
        let entries = library.newReleases()
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                KyroPodcastShelfHeader(title: "New Releases", caption: "\(entries.count) to listen", seeAll: showLatest)
                LazyVStack(spacing: 10) {
                    ForEach(entries.prefix(3)) { KyroPodcastEpisodeCard(entry: $0) }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    /// Present while empty so the lazy stack still starts its load.
    @ViewBuilder
    private var trending: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !charts.trending.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    NavigationLink { KyroPodcastTrendingPage() } label: {
                        KyroPodcastShelfHeader(title: "Trending", caption: "Apple Podcasts Trending Episodes")
                            .overlay(alignment: .trailing) {
                                Text("See All").font(.subheadline.weight(.semibold)).foregroundStyle(KyroSignature.secondary)
                                    .padding(.trailing, 20)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("See All Trending Episodes")
                    KyroPodcastRankedColumns(items: charts.trending.prefix(20).map(KyroPodcastRankedItem.init)) {
                        searchFocused = false
                        discovery.open($0.request)
                    }
                }
            }
        }
        .frame(minHeight: 1)
        .task(id: region.storefront) { await charts.loadTrending() }
    }

    private var networks: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink { KyroPodcastNetworkDirectory(artwork: charts.networkArtwork) } label: {
                KyroPodcastShelfHeader(title: "Networks", caption: "Publishers on Apple Podcasts")
                    .overlay(alignment: .trailing) {
                        Text("See All").font(.subheadline.weight(.semibold)).foregroundStyle(KyroSignature.secondary)
                            .padding(.trailing, 20)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("See All Networks")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 8) {
                    ForEach(PodcastNetworkCatalog.all.prefix(12)) { network in
                        NavigationLink {
                            KyroPodcastNetworkPage(network: network, artwork: charts.networkArtwork[network.flagship])
                        } label: {
                            KyroPodcastNetworkBadge(network: network, artwork: charts.networkArtwork[network.flagship])
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        .task { await charts.loadNetworkArtwork() }
    }

    private var collections: some View {
        VStack(alignment: .leading, spacing: 12) {
            KyroPodcastShelfHeader(title: "Kyro Collections", caption: "Curated themes built from Apple Podcasts genre charts")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(PodcastCollections.all) { collection in
                        NavigationLink { KyroPodcastCollectionPage(collection: collection) } label: {
                            KyroPodcastCollectionCard(collection: collection)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var spotlight: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                if !charts.spotlight.isEmpty {
                    NavigationLink { KyroPodcastCollectionPage(collection: spotlightCollection) } label: {
                        KyroPodcastShelfHeader(title: "Today’s Collection: \(spotlightCollection.title)",
                                               caption: "Kyro Collection · " + spotlightCollection.attribution)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    chartShelf(Array(charts.spotlight.prefix(15)))
                }
            }
            .frame(minHeight: 1)
            .task(id: region.storefront) { await charts.loadSpotlight(spotlightCollection) }
        }
    }

    /// Build 146: read-only. The region is changed in Podcast Settings.
    private var regionFooter: some View {
        VStack(spacing: 4) {
            Text("\(PodcastRegion.flag(region.storefront))  Discovery Region: \(region.name)")
                .font(.footnote.weight(.semibold)).foregroundStyle(KyroModernStyle.secondary)
            Text("Change it in Podcast Settings, under Appearance & Discover.")
                .font(.caption).foregroundStyle(KyroModernStyle.tertiary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var latest: some View {
        let entries = library.latest(limit: 8)
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                KyroPodcastShelfHeader(title: "Latest Episodes", seeAll: showLatest)
                LazyVStack(spacing: 10) {
                    ForEach(entries) { KyroPodcastEpisodeCard(entry: $0) }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

/// A square category tile (Build 143 Discover layout).
struct KyroPodcastCategoryTile: View {
    let category: PodcastCategory
    var selected = false
    var size: CGFloat = 86

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: category.symbol).font(.system(size: size * 0.3, weight: .semibold))
            Text(category.title).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .padding(6)
        .frame(width: size, height: size)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [selected ? KyroModernStyle.crimson : KyroModernStyle.crimsonDeep.opacity(0.75),
                                              KyroModernStyle.night.opacity(0.9)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? KyroPodcastPalette.accent : KyroPodcastPalette.chipStroke, lineWidth: selected ? 2 : 1))
        }
    }
}

/// Every Apple Podcasts category, each opening its full chart.
struct KyroPodcastGenreDirectory: View {
    let charts: KyroPodcastChartsModel
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
                ForEach(PodcastCategory.allCases) { category in
                    NavigationLink { KyroPodcastFullChart(selection: .init(category: category), charts: charts) } label: {
                        KyroPodcastCategoryTile(category: category, size: 104)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
    }
}

/// A large feature card from the top of the chart. Swiped by the listener;
/// nothing advances on its own.
private struct KyroPodcastFeatureCard: View {
    let entry: PodcastChartEntry
    let rank: Int
    let busy: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("TOP \(rank) · APPLE PODCASTS")
                        .font(.caption2.weight(.heavy)).tracking(1.5)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(KyroPodcastPalette.accent))
                    Text(entry.title).font(.title3.weight(.heavy)).lineLimit(2)
                    if !entry.summary.isEmpty {
                        Text(entry.summary).font(.footnote).foregroundStyle(KyroModernStyle.secondary).lineLimit(3)
                    } else if !entry.creator.isEmpty {
                        Text(entry.creator).font(.footnote).foregroundStyle(KyroModernStyle.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Label(busy ? "Opening…" : "Open Show", systemImage: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KyroModernStyle.night)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Capsule().fill(.white))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                KyroPodcastArtwork(url: entry.artwork, size: 128, decodeSize: 256)
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
            }
            .padding(18)
            .frame(height: 210)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: [KyroModernStyle.crimsonDeep, KyroModernStyle.night],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(KyroPodcastPalette.chipStroke))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the show")
    }
}

/// An episode in progress. The body opens details; the button resumes.
private struct KyroPodcastContinueCard: View {
    let entry: PodcastEntry

    var body: some View {
        HStack(spacing: 8) {
            KyroPodcastEpisodeLink(entry: entry) {
                HStack(spacing: 12) {
                    KyroPodcastArtwork(url: entry.artwork, size: 64, decodeSize: 128)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        KyroPodcastStatusProgress(entry: entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            KyroPodcastPlayButton(entry: entry, size: 32)
        }
        .padding(12)
        .frame(width: 300)
        .background(KyroModernStyle.card(cornerRadius: 16))
        .contextMenu { KyroPodcastEpisodeMenuItems(entry: entry) }
    }
}

/// See All for a chart: a ranked list, loaded only when opened.
struct KyroPodcastFullChart: View {
    struct Selection: Hashable, Identifiable {
        let category: PodcastCategory?
        var id: String { category?.rawValue ?? "top" }
    }
    let selection: Selection
    let charts: KyroPodcastChartsModel
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    /// Build 142: the overall chart can switch to Apple's Top Subscriber Shows.
    enum Ranking: String, CaseIterable { case top = "Top Shows", subscribers = "Top Subscriber Shows" }
    @State private var ranking = Ranking.top
    @State private var chart: PodcastChart?
    @State private var failed = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if selection.category == nil {
                    Picker("Chart", selection: $ranking) {
                        ForEach(Ranking.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text("Apple Podcasts · \(PodcastRegion.name(charts.country))")
                        .font(.caption).foregroundStyle(KyroModernStyle.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let chart {
                    ForEach(Array(chart.entries.enumerated()), id: \.element.id) { index, entry in
                        HStack(spacing: 4) {
                            NavigationLink {
                                KyroPodcastOpeningPage(request: entry.openingRequest)
                            } label: {
                                HStack(spacing: 12) {
                                    Text("\(index + 1)").font(.headline.monospacedDigit()).foregroundStyle(KyroModernStyle.secondary)
                                        .frame(width: 30)
                                    KyroPodcastArtwork(url: entry.artwork, size: 60, decodeSize: 120)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        Text(entry.creator).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            KyroPodcastSubscribeButton(request: entry.openingRequest)
                        }
                        .padding(10)
                        .background(KyroModernStyle.card(cornerRadius: 14))
                    }
                } else if failed {
                    Text("This chart is unavailable right now.").foregroundStyle(KyroModernStyle.secondary).padding(.top, 40)
                } else {
                    ProgressView().tint(.white).padding(.top, 40)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle(selection.category.map { "Top \($0.title)" } ?? "Popular in \(PodcastRegion.name(charts.country))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .task(id: ranking) {
            chart = nil
            failed = false
            do {
                if ranking == .subscribers, selection.category == nil {
                    let entries = try await charts.subscriberShows()
                    chart = PodcastChart(key: "subscriber", fetched: Date(), entries: entries)
                } else {
                    chart = try await charts.full(selection.category)
                }
            } catch { if !Task.isCancelled { failed = chart == nil } }
        }
    }
}

// MARK: - Library

/// Build 143: Library is one overview. Shortcuts lead one level deep to
/// New Releases, Continue Listening, Downloads, Saved Episodes, Playlists &
/// Filters and Listening History; Your Shows keeps search, sorting, grid or
/// list, OPML and RSS management.
struct KyroPodcastLibraryHome: View {
    /// `shows` is the overview itself; every other shelf is a pushed page.
    /// The raw values are kept from Build 135 ("Shows", "Latest", "Saved",
    /// "Downloads", "History") so stored state and links stay valid.
    enum Shelf: String, CaseIterable, Identifiable, Hashable {
        case shows = "Shows", new = "New", latest = "Latest", continueListening = "Continue Listening",
             downloads = "Downloads", saved = "Saved", playlists = "Playlists", history = "History",
             statistics = "Statistics"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .shows: "square.grid.2x2"
            case .new, .latest: "sparkles"
            case .continueListening: "headphones"
            case .downloads: "arrow.down.to.line"
            case .saved: "bookmark"
            case .playlists: "music.note.list"
            case .history: "clock.arrow.circlepath"
            case .statistics: "chart.bar.xaxis"
            }
        }
        var title: String {
            switch self {
            case .shows: "Your Shows"
            case .new, .latest: "New Releases"
            case .continueListening: "Continue Listening"
            case .downloads: "Downloads"
            case .saved: "Saved Episodes"
            case .playlists: "Playlists & Filters"
            case .history: "Listening History"
            case .statistics: "Listening Statistics"
            }
        }
        var subtitle: String {
            switch self {
            case .shows: "Your subscriptions"
            case .new, .latest: "Latest episodes from your shows"
            case .continueListening: "Resume unfinished episodes"
            case .downloads: "Listen offline"
            case .saved: "Your saved episodes"
            case .playlists: "Custom and smart playlists"
            case .history: "Previously played episodes"
            case .statistics: "Listening time, streaks and time saved"
            }
        }
        static let shortcuts: [Shelf] = [.latest, .continueListening, .downloads, .saved, .playlists, .history, .statistics]
    }

    @Binding var shelf: Shelf
    let openFeedEntry: () -> Void
    @AppStorage("kyrox.podcasts.libraryGrid") private var grid = true
    @State private var query = ""
    @State private var sort = PodcastLibrarySort.recentlyUpdated
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument: KyroPodcastOPMLFile?
    @State private var message: String?
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            // Build 153: Recently Listened and Most Listened Shows, customizable.
            KyroPodcastLibraryPersonalSections()
            shortcuts
            if library.isRefreshing { ProgressView("Refreshing feeds…").tint(.white).padding(.horizontal, 20) }
            if let message { Text(message).font(.footnote).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20) }
            shows
        }
        .padding(.bottom, 24)
        .navigationDestination(item: Binding(get: { shelf == .shows ? nil : shelf }, set: { shelf = $0 ?? .shows })) { shelf in
            KyroPodcastLibraryPage(shelf: shelf)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .kyroPodcastOPML, .data], onCompletion: importFile)
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .kyroPodcastOPML,
                      defaultFilename: "Kyro Podcasts") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    // MARK: Shortcuts

    private var shortcuts: some View {
        VStack(spacing: 0) {
            ForEach(Shelf.shortcuts) { item in
                Button { shelf = item } label: {
                    HStack(spacing: 14) {
                        Image(systemName: item.symbol).font(.title3).foregroundStyle(KyroPodcastPalette.accent).frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline.weight(.semibold))
                            Text(item.subtitle).font(.caption).foregroundStyle(KyroModernStyle.secondary)
                        }
                        Spacer()
                        if item == .latest {
                            KyroPodcastNewReleasesCount()
                        } else if let badge = badge(item) {
                            Text(badge).font(.caption.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(KyroPodcastPalette.chip))
                        }
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(KyroModernStyle.tertiary)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(item.subtitle)
                if item != Shelf.shortcuts.last {
                    Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.leading, 58)
                }
            }
        }
        .background(KyroModernStyle.card(cornerRadius: 18))
        .padding(.horizontal, 20)
    }

    private func badge(_ shelf: Shelf) -> String? {
        let count: Int
        switch shelf {
        case .downloads: count = downloads.completed.count
        case .saved: count = library.saved.count
        case .playlists: count = KyroPodcastPlaylists.shared.playlists.count
        default: return nil
        }
        return count > 0 ? "\(count)" : nil
    }

    // MARK: Your Shows

    private var latestDates: [String: Date] {
        var dates: [String: Date] = [:]
        for show in library.shows {
            if let date = library.entries(for: show, limit: 5).compactMap(\.episode.published).max() { dates[show.id] = date }
        }
        return dates
    }

    @ViewBuilder
    private var shows: some View {
        let sorted = PodcastLibrarySort.sorted(library.shows, by: sort, latest: sort == .recentlyUpdated ? latestDates : [:], matching: query)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("Your Shows").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text("\(library.shows.count)").font(.subheadline).foregroundStyle(KyroModernStyle.tertiary)
                Spacer()
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(PodcastLibrarySort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Text("Sort").font(.subheadline.weight(.semibold)).foregroundStyle(KyroPodcastPalette.accent).frame(minHeight: 44)
                }
                .accessibilityLabel("Sort")
                .accessibilityValue(sort.rawValue)
                Button { grid.toggle() } label: {
                    Image(systemName: grid ? "list.bullet" : "square.grid.2x2").foregroundStyle(KyroPodcastPalette.accent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(grid ? "Show as List" : "Show as Grid")
            }
            .padding(.horizontal, 20)
            if !library.shows.isEmpty {
                // Build 144: last successful refresh, failures and Retry.
                KyroPodcastRefreshStatusLine().padding(.horizontal, 20)
            }
            if library.shows.count > 6 {
                KyroAudioSearchField(hasText: !query.isEmpty, clear: { query = "" }) {
                    TextField("Search your shows", text: $query).autocorrectionDisabled()
                }
                .padding(.horizontal, 20)
            }
            if sorted.isEmpty {
                Text(library.shows.isEmpty ? "Subscribe in Discover, add an RSS feed, or import OPML." : "No matching shows.")
                    .font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.horizontal, 20)
            } else if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 14, alignment: .top)], spacing: 20) {
                    ForEach(sorted) { show in
                        NavigationLink { KyroPodcastShowView(initialShow: show, needsPageShelf: true) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                KyroPodcastGridArtwork(url: show.artwork)
                                    .padding(.bottom, 2)
                                Text(show.title).font(.caption.weight(.semibold)).lineLimit(2, reservesSpace: true)
                                Text(show.publisher.isEmpty ? " " : show.publisher)
                                    .font(.caption2).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(sorted) { show in
                        NavigationLink { KyroPodcastShowView(initialShow: show, needsPageShelf: true) } label: {
                            HStack(spacing: 12) {
                                KyroPodcastArtwork(url: show.artwork, size: 60, decodeSize: 128)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(show.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    if !show.publisher.isEmpty {
                                        Text(show.publisher).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").foregroundStyle(KyroModernStyle.tertiary)
                            }
                            .padding(10)
                            .background(KyroModernStyle.card(cornerRadius: 14))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func importFile(_ result: Result<URL, Error>) {
        Task {
            do {
                let url = try result.get()
                let feeds = try await Task.detached(priority: .userInitiated) {
                    let permitted = url.startAccessingSecurityScopedResource()
                    defer { if permitted { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    return try PodcastOPML.read(file.read(upToCount: PodcastOPML.byteLimit + 1) ?? Data())
                }.value
                let before = library.shows.count
                library.importFeeds(feeds)
                message = "Added \(library.shows.count - before) subscriptions. Refresh to load their episodes."
            } catch { message = error.localizedDescription }
        }
    }
}

/// Episodes left in New Releases. Its own view, so typing in the show search
/// doesn't recount; listening progress changes update it at once.
private struct KyroPodcastNewReleasesCount: View {
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let count = library.newReleases().count
        if count > 0 {
            Text("\(count)").font(.caption.weight(.bold).monospacedDigit())
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(KyroPodcastPalette.accent))
                .accessibilityLabel("\(count) episodes to listen")
        }
    }
}

/// One Library destination, pushed from the overview.
struct KyroPodcastLibraryPage: View {
    let shelf: KyroPodcastLibraryHome.Shelf
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var confirmClear = false
    /// Build 146: details are pushed by the page, so they stay open when
    /// finishing or marking an episode removes its row.
    @State private var openedEpisode: PodcastEntry?
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                switch shelf {
                case .playlists: KyroPodcastPlaylistsHome()
                default:
                    episodePage.padding(.horizontal, 20)
                        .environment(\.kyroPodcastEpisodeOpener, KyroPodcastEpisodeOpener { openedEpisode = $0 })
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .foregroundStyle(.white)
        .tint(KyroModernStyle.crimson)
        .siloPageBackground()
        .scrollDismissesKeyboard(shelf == .history ? .interactively : .automatic)
        .environment(\.colorScheme, .dark)
        .navigationTitle(shelf.title).navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openedEpisode) { KyroPodcastEpisodeDetailPage(entry: $0) }
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
        .confirmationDialog("Clear podcast listening history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { library.clearHistory() }
        } message: {
            Text("This removes history entries, not their listening progress or statistics.")
        }
    }

    @ViewBuilder
    private var episodePage: some View {
        switch shelf {
        case .new, .latest:
            let fresh = KyroPodcastEpisodePool.newEntries(limit: 99).count
            if fresh > 0 {
                HStack {
                    Text("\(fresh) new since you subscribed").font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
                    Spacer()
                    Button("Mark All Seen") { KyroPodcastPlaylists.shared.markSeen(library.shows.map(\.id)) }
                        .font(.subheadline.weight(.semibold))
                }
            }
            episodes(library.newReleases(),
                     empty: library.cachedLatestCount(upTo: 1) == 0 ? "Subscribe to a podcast to see its latest episodes."
                         : "You’re all caught up. Finished episodes leave New Releases.")
        case .continueListening:
            episodes(library.continuing(), empty: "Episodes you have started appear here.")
        case .downloads:
            Text("On this device: " + ByteCountFormatter.string(fromByteCount: downloads.storage, countStyle: .file))
                .font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
            let entries = library.retainedEntries.filter { downloads.hasDownload($0) || downloads.status[$0.id] != nil }
                .sorted { $0.episode.title.localizedStandardCompare($1.episode.title) == .orderedAscending }
            episodes(entries, empty: "Download an episode to listen offline.")
        case .saved:
            episodes(savedEntries, empty: "Save episodes from their menus or the player.")
        case .history:
            KyroPodcastHistoryContent { confirmClear = true }
        case .statistics:
            KyroPodcastStatisticsContent()
        case .shows, .playlists:
            EmptyView()
        }
    }

    private var savedEntries: [PodcastEntry] {
        var seen = Set<String>()
        return (library.retainedEntries + library.latest()).filter { library.saved.contains($0.id) && seen.insert($0.id).inserted }
    }

    @ViewBuilder
    private func episodes(_ entries: [PodcastEntry], empty: String) -> some View {
        if entries.isEmpty {
            Text(empty).font(.subheadline).foregroundStyle(KyroModernStyle.secondary).padding(.top, 12)
        } else {
            ForEach(entries) { KyroPodcastEpisodeCard(entry: $0) }
        }
    }
}

/// Grid artwork that fills its column at any width.
struct KyroPodcastGridArtwork: View {
    let url: URL?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                LazyImage(request: url.flatMap {
                    PosterImageCache.displayRequest(url: $0, pointSize: CGSize(width: 160, height: 160), scale: scale)
                }) { state in
                    if let image = state.image { image.resizable().scaledToFill() }
                    else {
                        ZStack {
                            KyroModernStyle.surface
                            Image(systemName: "waveform").foregroundStyle(KyroPodcastPalette.accent)
                        }
                    }
                }
                .onDisappear(.cancel)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 6, y: 4)
            .accessibilityHidden(true)
    }
}

extension UTType {
    static var kyroPodcastOPML: UTType { UTType(filenameExtension: "opml", conformingTo: .xml) ?? .xml }
}

struct KyroPodcastOPMLFile: FileDocument {
    static let readableContentTypes: [UTType] = [.kyroPodcastOPML]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents: data) }
}

/// Direct RSS entry, from Discover's menu or the Library menu.
struct KyroPodcastFeedEntrySheet: View {
    @Bindable var discovery: KyroPodcastDiscoveryState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("https://example.com/feed.xml", text: $discovery.address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focused).submitLabel(.go).onSubmit(open)
            } header: {
                Text("Public RSS Feed")
            } footer: {
                Text("Kyro opens public podcast feeds directly. Private or authenticated feeds aren’t supported.")
            }
            if let problem = discovery.problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Add RSS Feed").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Open", action: open).disabled(discovery.address.isEmpty) }
        }
        .onAppear { focused = true }
    }

    private func open() {
        discovery.openFeed()
        if discovery.problem == nil { dismiss() }
    }
}
#endif
