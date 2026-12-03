#if os(iOS)
import Nuke
import NukeUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct KyroAudioHeader<Actions: View>: View {
    let title: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack {
            Text(title)
                .font(.title2.bold()).foregroundStyle(KyroSignature.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            actions()
        }
    }
}

struct KyroAudioSearchField<Field: View>: View {
    let hasText: Bool
    let clear: () -> Void
    @ViewBuilder let field: () -> Field

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(KyroSignature.secondary).accessibilityHidden(true)
            field()
            if hasText {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(KyroSignature.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background { KyroControlSurface() }
    }
}

struct KyroAudioProblem: View {
    let title: String
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "exclamationmark.circle").font(.headline)
            Text(message).font(.subheadline).foregroundStyle(KyroSignature.secondary)
            Button("Retry", action: retry).buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background { KyroControlSurface() }
    }
}

struct KyroAudioSectionPicker<Selection: Hashable>: View {
    let title: String
    @Binding var selection: Selection
    let options: [Selection]
    let name: (Selection) -> String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { Text(name($0)).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

/// Local audio is usable before server setup or sign-in. This does not
/// navigate, authenticate or change state in the Silo server flow.
struct KyroAudioGuestAccess: ViewModifier {
    @State private var presented = false
    @State private var presentsSocial = false
    @State private var letterboxd = LetterboxdSocialStore.shared
    @State private var browsing = KyroPodcastBrowsing()
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button("Browse Podcasts Without Signing In", systemImage: "headphones") { presented = true }
                Button(letterboxd.settings.enabled ? "Browse Letterboxd Social" : "Set Up Letterboxd Social",
                       systemImage: "person.2") { presentsSocial = true }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.vertical, 8)
        }
        .sheet(isPresented: $presented) {
            NavigationStack {
                KyroPodcastBrowser(isSecondaryDestination: true, browsing: browsing)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { presented = false } }
                    }
            }
            .modifier(KyroPodcastPresentation())
            .modifier(KyroRadioNowPlayingPresentation()) // shared accessory can still show an existing Radio session
        }
        .sheet(isPresented: $presentsSocial) {
            NavigationStack {
                LetterboxdSocialView(router: nil)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { presentsSocial = false } }
                    }
            }
        }
    }
}

@MainActor @Observable
final class KyroPodcastBrowsing {
    static let shared = KyroPodcastBrowsing()
    var widgetEpisode: PodcastEntry?
    /// Build 153: Library-first. Explicit links still pick any section.
    var section: KyroPodcastBrowser.Section = .library
    var libraryShelf: KyroPodcastLibraryHome.Shelf = .shows
    /// Set by the header's search button; Discover focuses its search field.
    var focusSearch = false
    let discovery = KyroPodcastDiscoveryState()
    let charts = KyroPodcastChartsModel()
}

@MainActor
struct KyroPodcastBrowser: View {
    /// Build 143: exactly three sections. Library holds New Releases,
    /// Continue Listening, Downloads, Saved, Playlists & Filters, History and
    /// Your Shows (Build 142's Playlists section moved into Library).
    enum Section: String, CaseIterable {
        // Build 153: Library first. Raw values are unchanged for stored state and links.
        case library = "Library", discover = "Discover", upNext = "Up Next"
    }
    let isSecondaryDestination: Bool
    @Bindable var browsing: KyroPodcastBrowsing
    @Environment(\.kyroShellHeader) private var shellHeader
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @Environment(\.scenePhase) private var scenePhase
    @State private var fallbackScroll = PageChromeScrollState()
    @State private var showSettings = false
    @State private var showFeedEntry = false
    @State private var isDisplayed = false
    private var section: Section { browsing.section }
    private var runway: CGFloat? { isSecondaryDestination ? nil : shellHeader?.runway }
    private var hosted: Bool { runway != nil }
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        @Bindable var discovery = browsing.discovery
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    if hosted {
                        // Build 164: Podcast Settings is in the header's page menu.
                        KyroAudioHeader(title: "Podcasts") { EmptyView() }
                    }
                    KyroPodcastSectionBar(selection: $browsing.section)
                    .accessibilityIdentifier("kyroPodcastSection")
                }
                .padding(.horizontal, 20)
                switch section {
                case .discover:
                    KyroPodcastDiscoverHome(discovery: discovery, charts: browsing.charts,
                                            showLibrary: { browsing.libraryShelf = .shows; browsing.section = .library },
                                            showLatest: { browsing.libraryShelf = .latest; browsing.section = .library },
                                            focusSearch: $browsing.focusSearch,
                                            openSettings: { showSettings = true },
                                            openFeedEntry: { showFeedEntry = true })
                case .library:
                    KyroPodcastLibraryHome(shelf: $browsing.libraryShelf, openFeedEntry: { showFeedEntry = true })
                case .upNext:
                    KyroPodcastUpNextHome()
                }
            }
            .padding(.top, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        // Build 144: pull to refresh every subscribed feed (bounded batches).
        .refreshable { await KyroPodcastRefreshCoordinator.shared.refresh(.manual) }
        .foregroundStyle(.white)
        .tint(KyroModernStyle.crimson)
        // Build 146: one backdrop for every section. Signature draws the dark
        // burgundy-to-black finish; Classic keeps Silo's own backdrop.
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let runway { Color.clear.frame(height: runway) }
        }
        .reportsPageChromeScroll(to: hosted ? shellHeader?.scrollState(for: .podcasts) ?? fallbackScroll : fallbackScroll)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if KyroAudioDestination.pageHostsNowPlayingBar(isSecondaryDestination: isSecondaryDestination,
                                                                shelfCoversPushedPages: shelfCoversPushedPages) {
                KyroRadioPageNowPlayingBar()
            }
        }
        .navigationTitle(hosted ? "" : "Podcasts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hosted ? .hidden : .visible, for: .navigationBar)
        .toolbar { if !hosted { ToolbarItemGroup(placement: .topBarTrailing) { actions } } }
        .kyroPageMenu(.podcasts, isActive: hosted) {
            [KyroPageMenuItem(id: "podcastSettings", title: "Podcast Settings",
                              systemImage: "gearshape") { showSettings = true }]
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                KyroPodcastSettings()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
            }
        }

        .sheet(isPresented: $showFeedEntry, onDismiss: discovery.openPendingFeed) {
            NavigationStack { KyroPodcastFeedEntrySheet(discovery: discovery) }
        }
        .navigationDestination(item: $discovery.destination) { request in
            KyroPodcastOpeningPage(request: request)
        }
        .navigationDestination(item: $browsing.widgetEpisode) { entry in
            KyroPodcastEpisodeDetailPage(entry: entry)
        }
        .task(id: discovery.submitted) {
            if section == .discover { await discovery.search() }
        }
        .onChange(of: section) { _, section in if section != .discover { discovery.cancel() } }
        .onAppear { isDisplayed = true }
        .onDisappear { isDisplayed = false }
        .task(id: isDisplayed && scenePhase == .active) {
            // Bounded, interval-gated batches (Build 133), never every feed at once.
            guard isDisplayed, scenePhase == .active else { return }
            // Build 144: interval-gated refresh plus new-episode downloads and notifications.
            await KyroPodcastRefreshCoordinator.shared.refresh(.open)
        }
    }

    /// Build 145: one Podcast Settings entry. Podcast search is Discover's
    /// field; Silo's global Search stays in the app header.
    private var actions: some View {
        Button { showSettings = true } label: {
            Image(systemName: "gearshape").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Podcast Settings")
    }
}

/// Build 143: the Podcasts section selector, in Kyro's crimson pill style.
struct KyroPodcastSectionBar: View {
    @Binding var selection: KyroPodcastBrowser.Section

    var body: some View {
        HStack(spacing: 4) {
            ForEach(KyroPodcastBrowser.Section.allCases, id: \.self) { section in
                let selected = section == selection
                Button { selection = section } label: {
                    Text(section.rawValue)
                        .font(.subheadline.weight(selected ? .bold : .semibold))
                        .foregroundStyle(selected ? .white : KyroModernStyle.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background {
                            if selected {
                                Capsule().fill(LinearGradient(colors: [KyroModernStyle.crimson, KyroModernStyle.crimsonDeep],
                                                              startPoint: .top, endPoint: .bottom))
                                    .shadow(color: KyroModernStyle.crimson.opacity(0.45), radius: 8, y: 2)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.black.opacity(0.45)).overlay(Capsule().strokeBorder(Color.white.opacity(0.08))))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Podcast section")
        .animation(.snappy(duration: 0.2), value: selection)
    }
}

struct KyroPodcastArtwork: View {
    let url: URL?
    let size: CGFloat
    var decodeSize: CGFloat? = nil
    var cachedOnly = false
    @Environment(\.displayScale) private var scale
    var body: some View {
        LazyImage(request: url.flatMap {
            var request = PosterImageCache.displayRequest(url: $0, pointSize: CGSize(width: decodeSize ?? size, height: decodeSize ?? size), scale: scale)
            if cachedOnly { request?.options.insert(.returnCacheDataDontLoad) }
            return request
        }) { state in
            if let image = state.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Color.siloSurfaceElevated
                    Image(systemName: "waveform").font(.system(size: size * 0.30, weight: .medium))
                        .foregroundStyle(KyroTheme.accentInk)
                }
            }
        }
        .onDisappear(.cancel)
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.11))
        .accessibilityHidden(true)
    }
}

@MainActor @Observable
final class KyroPodcastDiscoveryState {
    struct Search: Equatable {
        let term: String
        let id = UUID()
    }
    var query = ""
    var address = ""
    var submitted: Search?
    private var completedSearch: Search?
    var destination: PodcastShowOpeningRequest?
    private var pendingFeed: PodcastShowOpeningRequest?
    var results: [PodcastDiscovery.Result] = []
    var problem: String?
    var searching = false

    func cancel() {
        submitted = nil; searching = false
    }

    /// Search results replace Discover's shelves while a search is active.
    var isShowingResults: Bool { submitted != nil || searching }

    func clearSearch() {
        query = ""; submitted = nil; results = []; searching = false; problem = nil
    }

    func open(_ request: PodcastShowOpeningRequest) {
        problem = nil
        destination = request
    }

    func submit() {
        let term = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        if term.count >= 2 { submitted = Search(term: term) }
    }

    func openFeed() {
        guard let url = PodcastAddress.url(address) else { problem = PodcastError.invalidURL.localizedDescription; return }
        problem = nil
        pendingFeed = .init(title: "Public RSS Feed", artwork: nil, feed: url, appleID: nil, fromDirectory: false)
    }

    func openPendingFeed() {
        guard let pendingFeed else { return }
        self.pendingFeed = nil
        open(pendingFeed)
    }

    func search() async {
        guard let submitted, submitted != completedSearch else { return }
        searching = true; problem = nil; results = []
        defer { if self.submitted == submitted { searching = false } }
        do {
            let matches = try await PodcastDirectory.shared.search(submitted.term, country: PodcastRegionStore.shared.storefront)
            if !Task.isCancelled, self.submitted == submitted {
                results = matches
                completedSearch = submitted
            }
        } catch {
            if !Task.isCancelled, self.submitted == submitted { problem = "Couldn’t search Apple Podcasts. You can still open a public RSS feed directly." }
        }
    }

}

struct KyroPodcastOpeningPage: View {
    let request: PodcastShowOpeningRequest
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var show: PodcastShow?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let show {
                KyroPodcastShowView(initialShow: show, needsPageShelf: true)
            } else {
                VStack(spacing: 16) {
                    KyroPodcastArtwork(url: request.artwork, size: 92)
                    Text(request.title).font(.title2.bold()).multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    if let problem {
                        KyroAudioProblem(title: "Couldn’t Open Podcast", message: problem) {
                            self.problem = nil
                            attempt += 1
                        }
                    } else {
                        ProgressView("Opening public RSS feed…")
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .siloPageBackground()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
                }
                .navigationTitle("Podcast")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .task(id: attempt) {
            guard show == nil, problem == nil else { return }
            do {
                let resolved = try await request.resolve(lookup: {
                    try await PodcastCharts.shared.feed(appleID: $0, country: PodcastRegionStore.shared.storefront)
                }, load: { address, fromDirectory in
                    try await KyroPodcastLibrary.shared.preview(address, fromDirectory: fromDirectory)
                })
                if let appleID = request.appleID { KyroPodcastPlaylists.shared.remember(appleID: appleID, showID: resolved.id) }
                if !Task.isCancelled { show = resolved }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}

private struct KyroPodcastShowLabel: View {
    let title: String
    let publisher: String
    let artwork: URL?
    var body: some View {
        HStack(spacing: 12) {
            KyroPodcastArtwork(url: artwork, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                if !publisher.isEmpty { Text(publisher).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

/// Build 135: a show page with prominent cover art, show information,
/// subscription controls and a clean episode list.
struct KyroPodcastShowView: View {
    let initialShow: PodcastShow
    var needsPageShelf = false
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var error: String?
    @State private var refreshing = false
    @State private var expanded = false
    @State private var episodeQuery = ""
    @State private var episodeSort = PodcastEpisodeSort.newest
    @State private var episodeFilter = PodcastEpisodeShowFilter.all
    @State private var showSettings = false
    @State private var appliedSavedSort = false
    @State private var tab = KyroPodcastShowTab.episodes
    @State private var related: [PodcastRecommendationCandidate] = []
    // Build 161: follow choice and listening-status management.
    @State private var askingFollowStart = false
    @State private var pendingShowMark: PodcastMarkSource?
    @State private var markingBeforeDate = false
    @State private var selecting = false
    @State private var selection: Set<String> = []
    private let library = KyroPodcastLibrary.shared
    private var show: PodcastShow { library.show(for: initialShow.id) ?? initialShow }

    var body: some View {
        let subscribed = library.isSubscribed(show)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 14) {
                    KyroModernArtwork(url: show.artwork)
                        .frame(width: 220)
                    Text(show.title.isEmpty ? "Podcast" : show.title)
                        .font(.title2.weight(.heavy)).multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    if !show.publisher.isEmpty {
                        Text(show.publisher).font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
                    }
                    HStack(spacing: 12) {
                        Button(action: toggleSubscription) {
                            Label(subscribed ? "Subscribed" : "Subscribe", systemImage: subscribed ? "checkmark" : "plus")
                                .font(.headline)
                                .foregroundStyle(subscribed ? .white : KyroModernStyle.night)
                                .padding(.horizontal, 22).frame(height: 46)
                                .background(Capsule().fill(subscribed ? AnyShapeStyle(KyroModernStyle.crimson) : AnyShapeStyle(Color.white)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(subscribed ? "Unsubscribes" : "Adds this show to your library")
                        if subscribed {
                            Button { library.toggleFavorite(show) } label: {
                                Image(systemName: library.favoriteShows.contains(show.id) ? "heart.fill" : "heart")
                                    .frame(width: 46, height: 46)
                                    .background(Circle().fill(KyroPodcastPalette.chip))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(library.favoriteShows.contains(show.id) ? "Unfavorite Show" : "Favorite Show")
                            Button { Task { await refresh() } } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 46, height: 46)
                                    .background(Circle().fill(KyroPodcastPalette.chip))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Refresh Feed")
                            Button { showSettings = true } label: {
                                Image(systemName: "gearshape").frame(width: 46, height: 46)
                                    .background(Circle().fill(KyroPodcastPalette.chip))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Show Settings")
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                let entries = library.entries(for: show)
                // Build 153: "Comedy · 695 Episodes".
                let headline = PodcastLibraryShelves.headline(categories: show.categories, episodes: entries.count)
                if !headline.isEmpty {
                    Text(headline).font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
                        .frame(maxWidth: .infinity)
                }
                if refreshing { ProgressView("Refreshing feed…").tint(.white) }
                if let error {
                    KyroAudioProblem(title: "Podcast Feed Unavailable", message: error) {
                        Task { await refresh() }
                    }
                }
                // Build 153: Episodes, About, and More Like This when genuine candidates exist.
                KyroPodcastShowTabBar(selection: $tab, showsRelated: !related.isEmpty)
                switch tab {
                case .episodes: episodes(entries)
                case .about: about(entries)
                case .related: relatedShows
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .foregroundStyle(.white)
        .tint(KyroModernStyle.crimson)
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle(show.title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if needsPageShelf && !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .sheet(isPresented: $showSettings) { NavigationStack { KyroPodcastShowSettingsView(show: show) } }
        .sheet(isPresented: $markingBeforeDate) { KyroPodcastMarkBeforeDateSheet(show: show) }
        .confirmationDialog("Follow \(show.title.isEmpty ? "Podcast" : show.title)", isPresented: $askingFollowStart,
                            titleVisibility: .visible) {
            ForEach(PodcastFollowStart.allCases) { start in
                Button(start.title) { subscribe(start) }
            }
        } message: {
            Text("Choose where listening starts. Only New Episodes treats existing episodes as caught up, for shows you already follow elsewhere.")
        }
        .kyroPopupConfirmation(pendingShowMark.map(KyroPodcastListeningStatusMenu.confirmTitle) ?? "",
                            isPresented: Binding(get: { pendingShowMark != nil }, set: { if !$0 { pendingShowMark = nil } }),
                            message: pendingShowMark.map(KyroPodcastListeningStatusMenu.confirmMessage),
                            confirm: pendingShowMark.map(KyroPodcastListeningStatusMenu.confirmTitle) ?? "") {
            if let source = pendingShowMark {
                library.markShow(show, source: source)
            }
        }
        .task {
            if !appliedSavedSort {
                appliedSavedSort = true
                if let saved = KyroPodcastAutomation.shared.preferences(for: show.id).sort,
                   let sort = PodcastEpisodeSort(rawValue: saved) { episodeSort = sort }
            }
            await library.restore(show)
            if library.entries(for: show).isEmpty, !Task.isCancelled { await refresh() }
            related = await KyroPodcastRelatedShows.candidates(for: show, library: library)
        }
        .refreshable { await refresh() }
    }

    // MARK: Build 153 tabs

    @ViewBuilder private func episodes(_ entries: [PodcastEntry]) -> some View {
        let shown = PodcastEpisodeArrangement.arrange(entries, query: episodeQuery, sort: episodeSort, filter: episodeFilter,
                                                       facts: KyroPodcastEpisodePool.facts)
        if entries.isEmpty && !refreshing && error == nil {
            Text("This feed has no playable episodes.").foregroundStyle(KyroModernStyle.secondary)
        }
        if !entries.isEmpty {
          HStack(spacing: 10) {
            // One control for sort and filter: "Newest · All Episodes".
            Menu {
                Picker("Sort", selection: $episodeSort) {
                    ForEach(PodcastEpisodeSort.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Show", selection: $episodeFilter) {
                    ForEach(PodcastEpisodeShowFilter.allCases) { Text($0.rawValue).tag($0) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease")
                    Text("\(episodeSort.rawValue) · \(episodeFilter == .all ? "All Episodes" : episodeFilter.rawValue)")
                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(minHeight: 40)
                .background(Capsule().fill(KyroPodcastPalette.chip))
            }
            .accessibilityLabel("Sort and Filter Episodes")
            .accessibilityValue("\(episodeSort.rawValue), \(episodeFilter.rawValue)")
            Spacer(minLength: 0)
            // Build 161: listening status for this show's episodes.
            if library.isSubscribed(show) {
                KyroPodcastListeningStatusMenu(pending: $pendingShowMark, beforeDate: $markingBeforeDate,
                                               selecting: $selecting, selection: $selection)
            }
          }
        }
        if entries.count > 1 {
            KyroAudioSearchField(hasText: !episodeQuery.isEmpty, clear: { episodeQuery = "" }) {
                TextField("Search episodes", text: $episodeQuery).autocorrectionDisabled().submitLabel(.search)
            }
            if shown.isEmpty {
                Text("No episodes match.").font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
            }
        }
        if selecting {
            KyroPodcastSelectionBar(shown: shown, selection: $selection, selecting: $selecting)
            ForEach(shown) { KyroPodcastSelectableEpisodeRow(entry: $0, selection: $selection) }
        } else {
            ForEach(shown) { KyroPodcastShowEpisodeRow(entry: $0) }
        }
    }

    @ViewBuilder private func about(_ entries: [PodcastEntry]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !show.summary.isEmpty {
                Text(show.summary).font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
                    .lineLimit(expanded ? nil : 10)
                if show.summary.count > 500 {
                    Button(expanded ? "Show Less" : "Show More") { expanded.toggle() }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(KyroModernStyle.crimson)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if !show.publisher.isEmpty { LabeledContent("Publisher", value: show.publisher) }
                let genres = PodcastCategory.from(show.categories ?? []).map(\.title).sorted()
                if !genres.isEmpty { LabeledContent("Categories", value: genres.joined(separator: ", ")) }
                if !entries.isEmpty { LabeledContent("Episodes", value: "\(entries.count)") }
                if let latest = entries.compactMap(\.episode.published).max() {
                    LabeledContent("Latest Episode", value: latest.formatted(date: .abbreviated, time: .omitted))
                }
            }
            .font(.subheadline)
            .padding(14)
            .background(KyroModernStyle.card(cornerRadius: 14))
        }
    }

    @ViewBuilder private var relatedShows: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14)], spacing: 18) {
            ForEach(related) { candidate in
                NavigationLink { KyroPodcastOpeningPage(request: candidate.opening) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        KyroPodcastGridArtwork(url: candidate.artwork)
                        Text(candidate.title).font(.caption.weight(.semibold)).lineLimit(2)
                        Text(candidate.publisher).font(.caption2).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toggleSubscription() {
        if library.isSubscribed(show) {
            library.unsubscribe(show)
            KyroPodcastPlaylists.shared.reconcile(subscribed: library.shows.map(\.id))
        } else {
            askingFollowStart = true
        }
    }

    /// Build 161: Only New Episodes is first and the default.
    private func subscribe(_ start: PodcastFollowStart) {
        do { try library.subscribe(show, start: start) } catch { self.error = error.localizedDescription }
        KyroPodcastPlaylists.shared.reconcile(subscribed: library.shows.map(\.id))
    }

    private func refresh() async {
        guard !refreshing, library.isSubscribed(show) else { return }
        refreshing = true
        defer { refreshing = false }
        do { try await library.refresh(show); error = nil }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

/// Build 143: a show-page episode row. Title, a short notes preview, date and
/// length, listening and offline state; the body opens details and only the
/// Play button plays.
struct KyroPodcastShowEpisodeRow: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    // Build 153: episode artwork beside a full title, a short notes preview,
    // status, date and length, progress, then one action row. The body opens
    // details; only the Play button plays. No invented play counts.
    var body: some View {
        let progress = library.progress[entry.id]
        let saved = library.saved.contains(entry.id)
        VStack(alignment: .leading, spacing: 8) {
            KyroPodcastEpisodeLink(entry: entry) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        KyroPodcastEpisodeThumbnail(entry: entry)
                        Text(entry.episode.title).font(.headline).lineLimit(3)
                            .foregroundStyle(progress?.played == true || library.isDone(entry) ? KyroModernStyle.secondary : .white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    let preview = PodcastEpisodeText.preview(entry.episode.summary)
                    if !preview.isEmpty {
                        Text(preview).font(.footnote).foregroundStyle(KyroModernStyle.secondary).lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if entry.episode.explicit { Image(systemName: "e.square.fill").accessibilityLabel("Explicit") }
                        KyroPodcastStatusBadge(entry: entry)
                        Text(PodcastEpisodeText.meta(published: entry.episode.published, duration: entry.episode.duration))
                        if saved { Image(systemName: "bookmark.fill").accessibilityLabel("Saved") }
                        if downloads.hasDownload(entry) { Image(systemName: "arrow.down.circle.fill").accessibilityLabel("Downloaded") }
                    }
                    .font(.caption).foregroundStyle(KyroModernStyle.tertiary)
                    KyroPodcastStatusProgress(entry: entry)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                Menu { KyroPodcastEpisodeMoreItems(entry: entry) } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More Actions")
                KyroPodcastDownloadButton(entry: entry)
                Menu {
                    Button(saved ? "Remove from Saved" : "Save Episode", systemImage: saved ? "bookmark.slash" : "bookmark") {
                        library.toggleSaved(entry)
                    }
                    KyroPodcastQueueMenuItems(entry: entry)
                } label: {
                    Image(systemName: saved ? "checkmark.circle.fill" : "plus.circle").font(.title3)
                        .foregroundStyle(saved ? KyroModernStyle.crimson : .white).frame(width: 44, height: 44)
                }
                .accessibilityLabel(saved ? "Saved. Save or Add to Up Next" : "Save or Add to Up Next")
                KyroPodcastPlayButton(entry: entry, size: 34)
            }
            .foregroundStyle(.white)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
        .contextMenu { KyroPodcastEpisodeMenuItems(entry: entry) }
    }
}

struct KyroPodcastDownloadRows: View {
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared
    var body: some View {
        Section("Podcast Storage") {
            LabeledContent("On this device", value: ByteCountFormatter.string(fromByteCount: downloads.storage, countStyle: .file))
            let entries = library.retainedEntries.filter { downloads.hasDownload($0) || downloads.status[$0.id] != nil }
            if entries.isEmpty { Text("Download an episode from its menu to listen offline.").foregroundStyle(.secondary) }
            ForEach(entries.sorted { $0.episode.title.localizedStandardCompare($1.episode.title) == .orderedAscending }) {
                KyroPodcastEpisodeRow(entry: $0)
            }
        }
    }
}

/// A list row for playlists and storage. Build 143: the row body opens
/// details; the Play button plays.
struct KyroPodcastEpisodeRow: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        HStack(spacing: 8) {
            KyroPodcastEpisodeLink(entry: entry) {
                HStack(spacing: 12) {
                    KyroPodcastArtwork(url: entry.artwork, size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        HStack(spacing: 4) {
                            if entry.episode.explicit { Image(systemName: "e.square.fill").accessibilityLabel("Explicit") }
                            KyroPodcastStatusBadge(entry: entry)
                            if library.saved.contains(entry.id) { Image(systemName: "bookmark.fill").accessibilityLabel("Saved") }
                            if downloads.hasDownload(entry) { Image(systemName: "arrow.down.circle.fill").accessibilityLabel("Downloaded") }
                            Text(entry.showTitle).lineLimit(1)
                            if let date = entry.episode.published { Text(date, format: .dateTime.month(.abbreviated).day()) }
                        }.font(.caption).foregroundStyle(.secondary)
                        KyroPodcastStatusProgress(entry: entry)
                        if let status = downloads.status[entry.id] {
                            switch status {
                            case .downloading(let fraction):
                                if let fraction { ProgressView(value: fraction).accessibilityLabel("Download progress") }
                                else { ProgressView().controlSize(.small).accessibilityLabel("Downloading") }
                            case .failed(let error):
                                Text(error).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            KyroPodcastPlayButton(entry: entry, size: 30)
            Menu {
                KyroPodcastEpisodeMoreItems(entry: entry)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    .accessibilityLabel("Episode Actions")
            }
        }
    }
}

/// Up Next editor, used by the players and the Up Next page. Editing upcoming
/// episodes never changes the episode that is playing.
struct KyroPodcastQueueView: View {
    private let library = KyroPodcastLibrary.shared
    private let player = KyroPodcastPlayer.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    var body: some View {
        List {
            if let current = player.current {
                Section("Now Playing") {
                    KyroPodcastShowLabel(title: current.episode.title, publisher: current.showTitle, artwork: current.artwork)
                }
            }
            Section {
                if library.queue.entries.isEmpty { Text("Choose Play Next or Add to End of Up Next from an episode’s menu.").foregroundStyle(.secondary) }
                ForEach(library.queue.entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        KyroPodcastShowLabel(title: entry.episode.title, publisher: entry.showTitle, artwork: entry.artwork)
                        KyroPodcastStatusBadge(entry: entry)
                        KyroPodcastStatusProgress(entry: entry)
                    }
                        .swipeActions(edge: .leading) {
                            Button("Play", systemImage: "play.fill") { player.play(entry) }.tint(KyroModernStyle.crimson)
                        }
                }
                .onDelete { offsets in
                    let ids = offsets.compactMap { library.queue.entries.indices.contains($0) ? library.queue.entries[$0].id : nil }
                    for id in ids { library.removeFromQueue(id) }
                }
                .onMove { offsets, destination in
                    if let first = offsets.first { library.moveQueue(from: first, to: destination) }
                }
            } header: {
                Text("Up Next · " + KyroPodcastUpNextHome.summary(library.queue.entries))
            }
        }
        .navigationTitle("Up Next").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            ToolbarItemGroup(placement: .primaryAction) {
                if !library.queue.entries.isEmpty {
                    Button("Clear", role: .destructive) { confirmClear = true }
                    EditButton()
                }
            }
        }
        .confirmationDialog("Clear Up Next?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Up Next", role: .destructive) { library.clearQueue() }
        } message: { Text("The episode that is playing keeps playing.") }
    }
}

#endif
