#if os(tvOS)
import SwiftUI
import AVKit

/// The three IPTV browse modes. Continue Watching and Favorites come from Kyro's local IPTV
/// watch history, which is separate from Silo's server-side progress.
enum XtreamVODBrowseMode: Int, CaseIterable, Hashable {
    case catalog, continueWatching, favorites

    var title: String {
        switch self {
        case .catalog: return "All Titles"
        case .continueWatching: return "Continue Watching"
        case .favorites: return "Favorites"
        }
    }
}

/// Pure focus rules for the IPTV catalog page, kept out of the view so they can be tested.
enum TVXtreamVODFocusPlanner {
    enum Target: Equatable {
        /// The first title card.
        case firstCard(String)
        /// The selected browse-mode control, when the page has no titles to land on.
        case mode(XtreamVODBrowseMode)
        /// Titles are still loading; claim once they arrive.
        case wait
    }

    /// Entering the page from the top menu lands on the first title, like the Silo feed.
    static func entryTarget(itemIDs: [String], isLoading: Bool, mode: XtreamVODBrowseMode) -> Target {
        if let first = itemIDs.first { return .firstCard(first) }
        return isLoading ? .wait : .mode(mode)
    }

    /// Load the next page once focus nears the end of the loaded titles.
    static func shouldLoadMore(focusedIndex: Int, loadedCount: Int, hasMore: Bool, isLoading: Bool) -> Bool {
        hasMore && !isLoading && focusedIndex >= max(0, loadedCount - pagePrefetchDistance)
    }

    static let pageSize = 100
    static let pagePrefetchDistance = 15
}

/// One IPTV provider's Movies or Series catalog. Silo cards, collections and playback never pass
/// through this page, and it never shares the screen with the Silo feed.
///
/// Focus follows docs/tvos-focus.md: the control row is the page's top row and the only place
/// Up hands focus back to the top menu; everything else is the native focus graph. A top-menu
/// selection resets the scroll and lands on the first title.
struct TVXtreamVODView: View {
    let provider: LiveTVProvider
    let kind: XtreamVODKind
    let focusRequest: Int
    let isTopMenuFocused: Bool
    /// Space above the header. The tab page sits under the top menu; the Live TV full-screen
    /// cover has no menu above it.
    var topInset: CGFloat = TVTopMenuLayout.contentTopInset
    /// Side inset of the page. The tab page sits under a shell that ignores the side safe area;
    /// the Live TV cover is already inside it and passes 0.
    var horizontalInset: CGFloat = TVScreenLayout.pageHorizontalInset

    private enum Field: Hashable {
        case search, mode(XtreamVODBrowseMode), refresh, card(String)
    }

    @State private var vod = XtreamVODService.shared
    @State private var items: [XtreamVODItem] = []
    @State private var totalCount = 0
    @State private var hasMore = false
    @State private var query = ""
    /// The query the visible titles were loaded for, so the search debounce only reloads on change.
    @State private var loadedQuery = ""
    @State private var mode: XtreamVODBrowseMode = .catalog
    @State private var isLoading = true
    @State private var loadGeneration = 0
    @State private var selected: XtreamVODItem?
    @State private var entryRequest = 0
    @State private var pendingEntryClaim = false
    /// The first-title claim just made, kept briefly so a claim the engine lost can be made again once.
    @State private var entryClaim: (id: String, at: Date)?
    @FocusState private var focused: Field?

    private let columns = TVXtreamVODLayout.columns

    var body: some View {
        VStack(alignment: .leading, spacing: TVScreenLayout.sectionSpacing) {
            header
            controls
            if let progress = vod.progress, Self.showsImportStatus(progress, providerID: provider.id, kind: kind) {
                importStatus(progress)
            }
            grid
        }
        .padding(.horizontal, horizontalInset)
        .padding(.top, topInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TVKyroAmbientBackdrop().ignoresSafeArea())
        .tvObserveFocus(kind == .movie ? "IPTV-Movies" : "IPTV-Series", value: focused)
        .onChange(of: kind, initial: true) { _, value in TVFocusDiagnostics.value("state", "IPTV-VOD", "kind", value) }
        .onChange(of: isLoading) { _, value in TVFocusDiagnostics.value("state", "IPTV-VOD", "loading", value) }
        .onChange(of: mode) { _, value in TVFocusDiagnostics.value("state", "IPTV-VOD", "mode", value) }
        .task(id: "\(provider.id)-\(kind.rawValue)-\(vod.revision)-\(mode.rawValue)") { await reload() }
        .task(id: query) {
            guard query != loadedQuery else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await reload()
        }
        .onAppear { requestEntry(focusRequest > 0 ? focusRequest : 1) }
        .onChange(of: focusRequest) { _, request in requestEntry(request) }
        .onChange(of: isTopMenuFocused) { _, menuOwnsFocus in if menuOwnsFocus { pendingEntryClaim = false } }
        .sheet(item: $selected) { item in TVXtreamVODDetailView(item: item) }
    }

    // MARK: - Header and controls

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(provider.name)
                .font(.system(size: 48, weight: .bold))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 25))
                .foregroundStyle(KyroTheme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = ["IPTV \(kind.title)"]
        if mode == .catalog, totalCount > 0 { parts.append("\(totalCount.formatted()) titles") }
        if let refreshed = vod.refreshedAt(providerID: provider.id) {
            parts.append("Updated \(refreshed.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }

    /// The page's single top row. Up from any control reaches the top menu natively.
    private var controls: some View {
        HStack(spacing: 18) {
            TextField("Search \(kind.title.lowercased())", text: $query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search \(kind.title.lowercased())")
                .font(.system(size: 25))
                .padding(.horizontal, 18)
                .frame(width: 440, height: 58)
                .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 12))
                .focused($focused, equals: .search)
            ForEach(XtreamVODBrowseMode.allCases, id: \.self) { option in
                Button(option.title) { mode = option }
                    .buttonStyle(TVKyroChipStyle(isSelected: mode == option))
                    .focused($focused, equals: .mode(option))
            }
            Spacer(minLength: 0)
            if isLoading { ProgressView() }
            // Stays enabled while importing: a disabled button loses focus, and
            // `refresh` already returns `.alreadyRunning` for a repeat press.
            Button(vod.activeProviderID != nil ? "Refreshing Catalog" : "Refresh Catalog") {
                Task { await vod.refresh(providerID: provider.id) }
            }
                .buttonStyle(TVKyroChipStyle())
                .focused($focused, equals: .refresh)
        }
        .focusSection()
    }

    // MARK: - Grid

    private var grid: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if items.isEmpty && !isLoading {
                Text(emptyMessage)
                    .font(.system(size: 26))
                    .foregroundStyle(Color.siloSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 30)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: TVXtreamVODLayout.rowSpacing) {
                    ForEach(items) { item in
                        Button { selected = item } label: {
                            TVXtreamVODPosterCard(item: item, providerName: provider.name,
                                                  progress: progressFraction(item))
                        }
                        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 14))
                        .focused($focused, equals: .card(item.id))
                    }
                }
            }
        }
        // Runs to the screen's side and bottom edges; margins keep resting cards in the safe area
        // and leave room for the focused card's lift (Build 98 clipped 24 pt inside the page).
        .tvEdgeToEdgeScroll(horizontalBleed: max(horizontalInset, TVScreenLayout.focusRoom))
        .onChange(of: focused) { _, field in
            reassertLostEntryClaim(field)
            guard case .card(let id)? = field, let index = items.firstIndex(where: { $0.id == id }) else { return }
            if TVXtreamVODFocusPlanner.shouldLoadMore(focusedIndex: index, loadedCount: items.count,
                                                       hasMore: hasMore, isLoading: isLoading) {
                Task { await loadMore() }
            }
        }
        .modifier(TVMenuEntryScroll(request: entryRequest, isTopMenuFocused: isTopMenuFocused,
                                    onReady: { _ in claimEntryFocus() }))
    }

    private var emptyMessage: String {
        switch mode {
        case .catalog:
            if !query.isEmpty { return "No \(kind.title.lowercased()) match “\(query)”." }
            return "No \(kind.title.lowercased()) imported yet. Refresh the catalog, or check this provider in Live TV Providers."
        case .continueWatching: return "Nothing in progress. \(kind.title) you start from this provider appear here."
        case .favorites: return "No favorites yet. Add titles from their detail page."
        }
    }

    private func progressFraction(_ item: XtreamVODItem) -> Double? {
        guard kind == .movie else { return nil }
        let state = vod.watchState(for: item)
        guard state.duration > 0, state.position > 0, !state.completed else { return nil }
        return min(1, state.position / state.duration)
    }

    // MARK: - Focus

    private func requestEntry(_ request: Int) {
        TVFocusDiagnostics.record("scheduled", "IPTV-VOD", "requestEntry")
        guard request > 0, !isTopMenuFocused else { return }
        entryRequest = request
    }

    private func claimEntryFocus() {
        guard !isTopMenuFocused else { return }
        switch TVXtreamVODFocusPlanner.entryTarget(itemIDs: items.prefix(1).map(\.id), isLoading: isLoading, mode: mode) {
        case .firstCard(let id):
            TVFocusDiagnostics.value("request", "IPTV-VOD", "entryCard", Field.card(id))
            focused = .card(id); pendingEntryClaim = false
            entryClaim = (id, Date())
        case .mode(let option):
            TVFocusDiagnostics.value("request", "IPTV-VOD", "entryMode", Field.mode(option))
            focused = .mode(option); pendingEntryClaim = false
        case .wait: pendingEntryClaim = true
        }
    }

    /// The claim above can land before the grid has laid its cards out (the page reloads right as
    /// it opens): the engine then settles on the first control, Search, and the page opens on the
    /// wrong element (hosted run 44919483746: Search movies instead of the first poster). When
    /// focus moves from the claim to a control within a moment of it, with no top menu involved,
    /// the claim is made once more one turn later. Later moves are the user's and are left alone.
    private func reassertLostEntryClaim(_ field: Field?) {
        guard let claim = entryClaim else { return }
        if case .card? = field { entryClaim = nil; return }
        guard Date().timeIntervalSince(claim.at) < 1.5, !isTopMenuFocused, field != nil else { return }
        entryClaim = nil
        TVFocusDiagnostics.value("request", "IPTV-VOD", "entryCardReasserted", Field.card(claim.id))
        DispatchQueue.main.async {
            guard !isTopMenuFocused, items.contains(where: { $0.id == claim.id }) else { return }
            focused = .card(claim.id)
        }
    }

    // MARK: - Data

    private func reload() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        let result: [XtreamVODItem]
        var more = false
        switch mode {
        case .catalog:
            result = await vod.page(providerID: provider.id, kind: kind, query: query)
            more = result.count >= TVXtreamVODFocusPlanner.pageSize
            let count = await vod.count(providerID: provider.id, kind: kind)
            if generation == loadGeneration { totalCount = count }
        case .continueWatching, .favorites:
            let personal = await vod.personalItems(providerID: provider.id, kind: kind,
                                                   favorites: mode == .favorites)
            result = query.isEmpty ? personal : personal.filter { $0.title.localizedCaseInsensitiveContains(query) }
        }
        // A newer reload owns the state; never leave the spinner stuck on a superseded one.
        guard generation == loadGeneration else { return }
        let focusedCardSurvives: Bool = {
            guard case .card(let id)? = focused else { return true }
            return result.contains { $0.id == id }
        }()
        items = result
        loadedQuery = query
        hasMore = more
        isLoading = false
        if pendingEntryClaim {
            claimEntryFocus()
        } else if !focusedCardSurvives {
            TVFocusDiagnostics.record("request", "IPTV-VOD", "focusedCardRemoved; firstCardOrMode")
            // The focused title disappeared (new query or mode): move to its nearest neighbour.
            focused = result.first.map { .card($0.id) } ?? .mode(mode)
        }
    }

    private func loadMore() async {
        guard mode == .catalog, hasMore, !isLoading else { return }
        let generation = loadGeneration
        isLoading = true
        let next = await vod.page(providerID: provider.id, kind: kind, query: query, offset: items.count)
        guard generation == loadGeneration else { return }
        let known = Set(items.map(\.id))
        items += next.filter { !known.contains($0.id) }
        hasMore = next.count >= TVXtreamVODFocusPlanner.pageSize
        isLoading = false
    }

    // MARK: - Import status

    /// In-progress imports show on every page of the provider; a finished import shows only
    /// where this page's own catalog failed, so a Movies failure does not clutter Series.
    static func showsImportStatus(_ progress: XtreamVODImportProgress, providerID: UUID, kind: XtreamVODKind) -> Bool {
        guard progress.providerID == providerID else { return false }
        switch progress.stage {
        case .connecting, .downloading, .importing: return true
        case .ready: return false
        case .failed, .cancelled:
            switch kind == .movie ? progress.movieResult : progress.seriesResult {
            case .failed, .unsupported, .authentication, .cancelled: return true
            case .notSelected, .waiting, .loading, .ready, .empty: return false
            }
        }
    }

    private func importStatus(_ progress: XtreamVODImportProgress) -> some View {
        let count: XtreamVODImportCount
        let stage: String
        switch progress.stage {
        case .connecting: count = kind == .movie ? progress.movies : progress.series; stage = "Connecting to provider"
        case .downloading(let active): count = active == .movie ? progress.movies : progress.series; stage = "Downloading \(active.title)"
        case .importing(let active): count = active == .movie ? progress.movies : progress.series; stage = "Importing \(active.title)"
        case .ready: count = kind == .movie ? progress.movies : progress.series; stage = "Ready"
        case .failed: count = kind == .movie ? progress.movies : progress.series; stage = "Import failed"
        case .cancelled: count = kind == .movie ? progress.movies : progress.series; stage = "Import cancelled"
        }
        return HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text(stage).font(.system(size: 24, weight: .semibold))
                if case .importing = progress.stage, let fraction = count.fraction {
                    ProgressView(value: fraction).frame(maxWidth: 520)
                    Text("\(count.processed.formatted()) / \(count.total.formatted()) source records · \(count.accepted.formatted()) imported")
                        .foregroundStyle(Color.siloSecondaryText)
                } else if progress.stage != .failed && progress.stage != .cancelled {
                    ProgressView()
                }
                if let message = progress.message {
                    Text(message).foregroundStyle(Color.siloSecondaryText).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            if vod.activeProviderID == provider.id {
                Button("Cancel Import") { vod.cancel() }.buttonStyle(TVKyroChipStyle())
            } else if progress.stage == .failed || progress.stage == .cancelled {
                Button("Retry Import") { Task { await vod.refresh(providerID: provider.id) } }
                    .buttonStyle(TVKyroChipStyle())
            }
        }
        .font(.system(size: 23))
        .padding(20)
        .background(Color.siloSurface.opacity(0.9), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// IPTV VOD poster grid geometry: six across at 1080p, like the library pages.
enum TVXtreamVODLayout {
    static let cellWidth: CGFloat = 252
    static let columnSpacing: CGFloat = 34
    static let rowSpacing: CGFloat = 38
    static let columns = [GridItem(.adaptive(minimum: cellWidth), spacing: columnSpacing)]

    static func columnCount(width: CGFloat) -> Int {
        TVScreenLayout.adaptiveColumnCount(width: width, minimum: cellWidth, spacing: columnSpacing)
    }
}

/// 2:3 artwork, title, and a resume bar.
private struct TVXtreamVODPosterCard: View {
    let item: XtreamVODItem
    let providerName: String
    let progress: Double?

    private let width = TVXtreamVODLayout.cellWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                artwork
                    .frame(width: width, height: width * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let progress {
                    TVKyroProgressLine(value: progress).padding(14)
                }
            }
            Text(item.title)
                .font(.system(size: 25, weight: .semibold))
                .lineLimit(2)
                .frame(width: width, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.category), \(providerName)")
    }

    @ViewBuilder
    private var artwork: some View {
        TVXtreamPoster(item: item)
    }
}

/// The provider's poster, or the title on a plain card when it has none.
private struct TVXtreamPoster: View {
    let item: XtreamVODItem

    var body: some View {
        if let poster = item.poster, let url = URL(string: poster) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.siloSurface
            VStack(spacing: 10) {
                Image(systemName: item.kind == .movie ? "film" : "tv")
                    .font(.system(size: 40, weight: .semibold))
                Text(item.title)
                    .font(.system(size: 23, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 10)
            }
            .foregroundStyle(Color.siloSecondaryText)
        }
    }
}

/// An IPTV title. Movies put everything beside the poster; series list their episodes on the right,
/// like the library's own series page. Back closes the page.
private struct TVXtreamVODDetailView: View {
    let item: XtreamVODItem
    @State private var vod = XtreamVODService.shared
    @State private var detail: XtreamVODDetail?
    @State private var error: String?
    @State private var season = 1
    @State private var playback: XtreamVODPlayback?
    @State private var loadAttempt = 0
    @FocusState private var primaryFocused: Bool
    @FocusState private var focusedSeason: Int?

    /// The watch state lives in UserDefaults, which SwiftUI cannot observe. Reading `revision`
    /// (bumped on every save) is what re-renders the labels: without it, Select on Add Favorite
    /// saved the change but the button kept saying "Add Favorite" (hosted run 44876546150).
    private var watchState: XtreamVODWatchState {
        _ = vod.revision
        return vod.watchState(for: item)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            summary
                .frame(width: item.kind == .series ? 700 : nil, alignment: .leading)
                .frame(maxWidth: item.kind == .series ? nil : .infinity, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: item.kind == .series ? .top : .center)
                .defaultFocus($primaryFocused, true, priority: .userInitiated)
                .focusSection()
            if item.kind == .series { episodes }
        }
        .padding(.horizontal, TVScreenLayout.overscan.leading)
        .padding(.top, TVScreenLayout.overscan.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TVKyroAmbientBackdrop().ignoresSafeArea())
        .ignoresSafeArea()
        .defaultFocus($primaryFocused, true)
        .task(id: loadAttempt) {
            do {
                let result = try await vod.detail(for: item)
                detail = result
                error = nil
                season = upNext?.season ?? 1
            } catch { self.error = (error as? LocalizedError)?.errorDescription ?? "Details unavailable" }
        }
        .fullScreenCover(item: $playback) { entry in TVXtreamVODPlayerView(entry: entry) }
    }

    // MARK: Summary and actions

    private var summary: some View {
        let layout = item.kind == .movie
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 70))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 30))
        return layout {
            TVXtreamPoster(item: item)
                .frame(width: item.kind == .movie ? 460 : 240, height: item.kind == .movie ? 690 : 360)
                .clipShape(RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 20) {
                Text(item.title)
                    .font(.system(size: item.kind == .movie ? 66 : 48, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(facts).font(.system(size: 27)).foregroundStyle(KyroTheme.textSecondary).lineLimit(2)
                if let summary = detail?.summary ?? item.summary, !summary.isEmpty {
                    Text(summary).font(.system(size: 27)).lineSpacing(5).lineLimit(item.kind == .movie ? 5 : 4)
                }
                actions.padding(.top, 10)
                if let error { Text(error).foregroundStyle(KyroTheme.accentInk).font(.system(size: 25)) }
            }
            .frame(maxWidth: 1000, alignment: .leading)
        }
    }

    private var facts: String {
        var parts = [detail?.genre ?? item.genre ?? item.category]
        if item.kind == .movie, let duration = detail?.duration, duration >= 60 {
            parts.append(MediaTextFormatting.runtime(minutes: Int(duration / 60)) ?? "")
        }
        if let rating = detail?.rating ?? item.rating, (Double(rating) ?? 0) > 0 { parts.append("\(rating)/10") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var actions: some View {
        HStack(spacing: 18) {
            if item.kind == .movie {
                Button { play(nil) } label: { Label(movieTitle, systemImage: "play.fill") }
                    .buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused($primaryFocused)
            }
            if item.kind == .series, detail?.episodes.isEmpty != true {
                // Stays focusable while the episodes load, so the page always has its entry.
                Button { if let next = upNext { play(next) } } label: { Label(seriesTitle, systemImage: "play.fill") }
                    .buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused($primaryFocused)
            }
            Button { vod.setFavorite(!watchState.favorite, for: item) } label: {
                Label(watchState.favorite ? "Remove Favorite" : "Add Favorite",
                      systemImage: watchState.favorite ? "heart.fill" : "heart")
            }
            .buttonStyle(TVKyroActionStyle())
            if error != nil, detail == nil {
                Button("Try Again") { loadAttempt += 1 }.buttonStyle(TVKyroActionStyle())
            }
        }
    }

    private var seriesTitle: String {
        guard let next = upNext else { return "Play" }
        let verb = vod.watchState(for: item, episode: next).position > 0 ? "Resume" : "Play"
        return "\(verb) S\(next.season):E\(next.number)"
    }

    private var movieTitle: String {
        let state = watchState
        guard state.position > 0, !state.completed else { return "Play Movie" }
        guard state.duration > state.position else { return "Resume Movie" }
        return "Resume, \(max(1, Int((state.duration - state.position) / 60))) min left"
    }

    // MARK: Episodes

    private var seasons: [Int] { Array(Set((detail?.episodes ?? []).map(\.season))).sorted() }

    /// The episode in progress, else the first one not finished, else the first.
    private var upNext: XtreamVODEpisode? {
        guard let detail else { return nil }
        let states = detail.episodes.map { ($0, vod.watchState(for: item, episode: $0)) }
        return (states.first { $0.1.position > 0 && !$0.1.completed } ?? states.first { !$0.1.completed })?.0
            ?? detail.episodes.first
    }

    private var episodes: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(seasons, id: \.self) { number in
                        Button("Season \(number)") { season = number }
                            .buttonStyle(TVKyroChipStyle(isSelected: season == number))
                            .focused($focusedSeason, equals: number)
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .focusSection()
            .defaultFocus($focusedSeason, season, priority: .userInitiated)
            if let detail {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(detail.episodes.filter { $0.season == season }) { episode in
                            let state = vod.watchState(for: item, episode: episode)
                            Button { play(episode) } label: {
                                TVEpisodeRowLabel<Color>(
                                    title: "\(episode.number). \(episode.title)",
                                    overview: episode.summary,
                                    status: TVEpisodeRowMetrics.status(position: state.position, duration: state.duration,
                                                                       isPlayed: state.completed, runtime: nil),
                                    progress: TVEpisodeRowMetrics.progress(position: state.position,
                                                                           duration: state.duration,
                                                                           isPlayed: state.completed),
                                    still: nil
                                )
                            }
                            .buttonStyle(TVEpisodeRowButtonStyle())
                        }
                    }
                    .padding(.vertical, TVScreenLayout.focusRoom)
                    .padding(.bottom, TVScreenLayout.overscan.bottom)
                }
                .id(season)
                .focusSection()
            } else if error == nil {
                TVEpisodeListPlaceholder()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func play(_ episode: XtreamVODEpisode?) {
        do {
            let url = try vod.playbackURL(for: item, episode: episode)
            playback = .init(item: item, episode: episode, url: url)
            error = nil
        } catch { self.error = (error as? LocalizedError)?.errorDescription ?? "Playback unavailable" }
    }
}

private struct XtreamVODPlayback: Identifiable {
    let id = UUID()
    let item: XtreamVODItem
    let episode: XtreamVODEpisode?
    let url: URL
}

private struct TVXtreamVODPlayerView: View {
    let entry: XtreamVODPlayback
    @Environment(\.dismiss) private var dismiss
    @State private var vod = XtreamVODService.shared
    @State private var player = AVPlayer()

    var body: some View {
        TVXtreamAVPlayer(player: player)
            .ignoresSafeArea()
            .onAppear {
                player.replaceCurrentItem(with: AVPlayerItem(url: entry.url))
                let saved = vod.watchState(for: entry.item, episode: entry.episode)
                if saved.position > 0, !saved.completed {
                    player.seek(to: CMTime(seconds: saved.position, preferredTimescale: 600))
                }
                player.play()
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    if !Task.isCancelled { saveProgress() }
                }
            }
            .onDisappear {
                saveProgress()
                player.pause()
                player.replaceCurrentItem(with: nil)
            }
            .onExitCommand { dismiss() }
    }

    private func saveProgress() {
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        vod.saveProgress(position: position, duration: duration, item: entry.item, episode: entry.episode)
    }
}

private struct TVXtreamAVPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}
#endif
