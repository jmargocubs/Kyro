#if os(tvOS)
import SwiftUI

struct TVPlayerChannelBrowser: View {
    let current: LiveTVChannel
    let channels: [LiveTVChannel]
    let favoriteIDs: Set<String>
    let onTune: (LiveTVChannel) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var category: String?
    @State private var favoritesOnly = false
    @State private var search = ""
    @State private var results: [LiveTVChannel] = []
    @State private var notice: String?
    @FocusState private var focusedCategory: CategoryFocus?

    private enum CategoryFocus: Hashable {
        case all, category(String)
    }

    init(current: LiveTVChannel, channels: [LiveTVChannel], favoriteIDs: Set<String>,
         onTune: @escaping (LiveTVChannel) -> Bool) {
        self.current = current
        self.channels = channels
        self.favoriteIDs = favoriteIDs
        self.onTune = onTune
        _category = State(initialValue: channels.contains { $0.category == current.category } ? current.category : nil)
    }

    private struct Filter: Equatable {
        let category: String?
        let favorites: Bool
        let search: String
    }

    var body: some View {
        TVPlayerPickerPanel(title: "Channels", subtitle: "Playing · " + current.name) {
            HStack(alignment: .top, spacing: 58) {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        categoryRow(nil)
                        ForEach(Set(channels.map(\.category)).sorted(), id: \.self) { categoryRow($0) }
                    }
                    .padding(14)
                }
                .frame(width: 430)
                .focusSection()
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        TextField("Search this category", text: $search)
                            .accessibilityLabel("Search channels")
                        Button { favoritesOnly.toggle() } label: {
                            Label(favoritesOnly ? "Favorites Only" : "Show Favorites",
                                  systemImage: favoritesOnly ? "star.fill" : "star")
                        }
                            .buttonStyle(TVKyroActionStyle())
                            .accessibilityAddTraits(favoritesOnly ? .isSelected : [])
                    }
                    if let notice { Text(notice).foregroundStyle(KyroTheme.accentInk) }
                    if results.isEmpty {
                        Text("No matching channels").foregroundStyle(KyroTheme.textSecondary)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 12) {
                                    ForEach(results) { channel in
                                        TVPlayerFeedRow(channel: channel, isCurrent: channel.id == current.id) {
                                            if onTune(channel) { dismiss() }
                                            else { notice = "This channel is no longer available." }
                                        }
                                        .id(channel.id)
                                    }
                                }
                                .padding(14)
                            }
                            .onAppear {
                                if results.contains(where: { $0.id == current.id }) {
                                    proxy.scrollTo(current.id, anchor: .center)
                                }
                            }
                        }
                    }
                }
                .focusSection()
            }
        }
        .defaultFocus($focusedCategory, category.map(CategoryFocus.category) ?? .all)
        .task(id: Filter(category: category, favorites: favoritesOnly, search: search)) {
            let filter = Filter(category: category, favorites: favoritesOnly, search: search)
            let channels = channels
            let favorites = favoriteIDs
            let work = Task.detached(priority: .userInitiated) {
                let query = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
                return channels.filter {
                    (filter.category == nil || $0.category == filter.category)
                        && (!filter.favorites || favorites.contains($0.id))
                        && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
                }
            }
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { results = found }
        }
    }

    private func categoryRow(_ value: String?) -> some View {
        Button(value ?? "All Categories") { category = value; notice = nil }
            .buttonStyle(TVKyroRowStyle(minHeight: 65, isSelected: value == category))
            .focused($focusedCategory, equals: value.map(CategoryFocus.category) ?? .all)
    }
}

/// The compact feed switcher over the picture (Experimental 6, after IMG_9131/9132): three tabs and
/// one row of cards along the bottom, so the program keeps playing in view. Alternate Feeds lists
/// only feeds confirmed to carry what is on now; each card says what this Apple TV has actually
/// measured, or "Not measured" / "Learning". The full Channels browser stays separate.
struct TVPlayerAlternateFeeds: View {
    let current: LiveTVChannel
    let channels: [LiveTVChannel]
    let service: LiveTVService
    let onTune: (LiveTVChannel) -> Bool

    enum Tab: String, CaseIterable, Identifiable {
        case alternates = "Alternate Feeds", favorites = "Favorites", recent = "Recent"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .alternates: "arrow.triangle.branch"
            case .favorites: "star.fill"
            case .recent: "clock.arrow.circlepath"
            }
        }
    }

    private enum Focus: Hashable { case tab(Tab), card(String) }

    @Environment(\.dismiss) private var dismiss
    @AppStorage(TVAlternateFeedLimit.storageKey) private var showTen = false
    @State private var tab: Tab = .alternates
    @State private var feeds: [LiveTVChannel] = []
    @State private var summaries: [String: TVSmartStreamSelection.Summary] = [:]
    @State private var isLoading = true
    @State private var selection: String?
    @State private var notice: String?
    @FocusState private var focus: Focus?

    private var limit: Int { TVAlternateFeedLimit.limit(expanded: showTen) }
    private static let listLimit = 20

    private var cards: [LiveTVChannel] {
        switch tab {
        case .alternates: [current] + feeds
        case .favorites: Array(service.favoriteChannels.prefix(Self.listLimit))
        case .recent: Array(service.recentlyWatchedChannels.prefix(Self.listLimit))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    ForEach(Tab.allCases) { item in
                        Button { tab = item } label: {
                            Label(item.rawValue, systemImage: item.symbol)
                        }
                        .buttonStyle(TVFeedTabStyle(isSelected: tab == item))
                        .focused($focus, equals: .tab(item))
                    }
                    Spacer(minLength: 0)
                    if let notice {
                        Text(notice).font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 3)
                    }
                }
                .focusSection()
                row
            }
            .padding(.horizontal, 30).padding(.top, 22).padding(.bottom, 16)
            // Experimental 8 (IMG_9167, bright ice): the game stays visible, but the panel blurs and
            // darkens what is directly behind the text. Translucent, not opaque.
            .background {
                let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
                shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                shape.fill(LinearGradient(colors: [Color.black.opacity(0.50), Color.black.opacity(0.66)],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay { RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.white.opacity(0.14)) }
            .padding(.horizontal, TVScreenLayout.overscan.leading)
            .padding(.bottom, TVScreenLayout.overscan.bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .defaultFocus($focus, .card(current.id))
        .onChange(of: focus) { _, next in
            if case .tab(let item) = next, item != tab { tab = item }
        }
        .onExitCommand { dismiss() }
        .task {
            feeds = await service.tvAlternateFeeds(for: current, among: channels, limit: limit)
            refreshSummaries()
            if !Task.isCancelled { isLoading = false }
        }
        .onChange(of: tab) { _, _ in refreshSummaries(); notice = nil }
        // A measurement of the playing feed (or any other) lands while the overlay is open.
        .onChange(of: service.smartStreamRevision) { _, _ in refreshSummaries() }
        .task(id: selection) {
            guard let requested = selection else { return }
            defer { selection = nil }
            guard tab == .alternates, requested != current.id else {
                if let channel = cards.first(where: { $0.id == requested }) {
                    if onTune(channel) { dismiss() } else { notice = "\(channel.name) is no longer available." }
                }
                return
            }
            notice = "Checking this feed…"
            // An airing can change while this overlay is open. Check again before the only tune.
            let latest = await service.tvAlternateFeeds(for: current, among: channels, limit: limit)
            guard !Task.isCancelled else { return }
            if let match = latest.first(where: { $0.id == requested }), onTune(match) { dismiss() }
            else { notice = "That feed is no longer confirmed."; feeds = latest; refreshSummaries() }
        }
    }

    @ViewBuilder
    private var row: some View {
        if tab == .alternates, isLoading {
            ProgressView("Checking the guide…").frame(height: Self.cardHeight)
        } else if tab == .alternates, feeds.isEmpty {
            HStack(spacing: 24) {
                card(current)
                Text("No other feed is confirmed to carry what’s on now.")
                    .font(.system(size: 24, weight: .medium)).foregroundStyle(Color.white.opacity(0.85))
            }
            .focusSection()
        } else if cards.isEmpty {
            Text(tab == .favorites ? "No favorite channels yet." : "No recently watched channels yet.")
                .font(.system(size: 24, weight: .medium)).foregroundStyle(Color.white.opacity(0.85))
                .frame(height: Self.cardHeight)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 22) {
                    ForEach(cards) { card($0) }
                }
                .padding(.vertical, 14).padding(.horizontal, 6)
            }
            .scrollClipDisabled()
            // A horizontal scroll view is greedy vertically; without this the panel grew to fill
            // the screen with empty space above the cards (IMG_9167).
            .fixedSize(horizontal: false, vertical: true)
            .focusSection()
        }
    }

    private static let cardHeight: CGFloat = 132
    /// Experimental 9: 40 pt wider than Experimental 8, so the score and Now Playing share a line.
    private static let cardWidth: CGFloat = 470

    /// Experimental 9 hierarchy (`TVSmartStreamSelection.CardContent`): score and Now Playing, then
    /// logo and name, then resolution and frame rate, then compact evidence. Score and Now Playing
    /// are drawn at full size; when both do not fit on one line they stack instead of truncating.
    private func card(_ channel: LiveTVChannel) -> some View {
        let isCurrent = channel.id == current.id
        let summary = tab == .alternates ? summaries[channel.id] : nil
        let content = summary.map(TVSmartStreamSelection.cardContent)
        return Button { selection = channel.id } label: {
            VStack(alignment: .leading, spacing: 9) {
                if summary != nil || isCurrent {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            if let summary { TVStreamScoreBadge(summary: summary) }
                            Spacer(minLength: 8)
                            if isCurrent { TVFeedNowPlaying() }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            if isCurrent { TVFeedNowPlaying() }
                            if let summary { TVStreamScoreBadge(summary: summary) }
                        }
                    }
                }
                HStack(spacing: 14) {
                    LiveTVChannelLogo(channel: channel, size: CGSize(width: 78, height: 44), placeholderStyle: .clear)
                    Text(channel.name).font(.system(size: 26, weight: .bold))
                        .lineLimit(2).minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let quality = content?.quality {
                    Text(quality).font(.system(size: 21, weight: .semibold)).opacity(0.9)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else if summary == nil, !isCurrent, !channel.category.isEmpty {
                    Text(channel.category).font(.system(size: 21, weight: .semibold)).opacity(0.85).lineLimit(1)
                }
                // Measured on this Apple TV only: plays, typical start, failures, factors measured.
                if let evidence = content?.evidence {
                    Text(evidence).font(.system(size: 19, weight: .medium)).opacity(0.78)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: Self.cardWidth, alignment: .topLeading)
        }
        .buttonStyle(TVFeedCardStyle(isCurrent: isCurrent))
        .focused($focus, equals: .card(channel.id))
        .accessibilityLabel([channel.name, isCurrent ? "Now playing" : nil, content?.score, content?.quality,
                             content?.evidence].compactMap(\.self).joined(separator: ", "))
    }

    private func refreshSummaries() {
        summaries = service.tvStreamSummaries(for: [current] + feeds)
    }
}

private struct TVFeedTabStyle: ButtonStyle {
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 24, weight: .semibold))
            .padding(.horizontal, 24).padding(.vertical, 12)
            .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
            .background(isFocused ? Color.white : (isSelected ? KyroTheme.accent.opacity(0.85) : Color.white.opacity(0.12)),
                        in: Capsule())
            .scaleEffect(isFocused ? 1.05 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

private struct TVFeedCardStyle: ButtonStyle {
    let isCurrent: Bool
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 22).padding(.vertical, 14)
            .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
            .shadow(color: .black.opacity(isFocused ? 0 : 0.55), radius: 2, y: 1)
            .background(isFocused ? Color.white : Color.black.opacity(isCurrent ? 0.50 : 0.42),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                if !isFocused, !isCurrent {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.16))
                }
            }
            .overlay {
                if isCurrent, !isFocused {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(KyroTheme.live.opacity(0.8), lineWidth: 2)
                }
            }
            .scaleEffect(isFocused ? 1.06 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 14, y: 8)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// The card's separate Now Playing indicator (Experimental 9).
private struct TVFeedNowPlaying: View {
    var body: some View {
        Label("Now Playing", systemImage: "dot.radiowaves.left.and.right")
            .font(.system(size: 19, weight: .heavy))
            .foregroundStyle(KyroTheme.live)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A stream's confidence headline, shared by the Alternate Feeds cards and the full-screen
/// player's technical row. Shape and colour say how much evidence there is; the words say it
/// outright ("Estimated", "Preliminary 72", "Verified 88"). Always drawn at full size.
struct TVStreamScoreBadge: View {
    let summary: TVSmartStreamSelection.Summary
    var fontSize: CGFloat = 21
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let tint: Color = switch summary.state {
        case .scored(_, .verified): Color(red: 0.30, green: 0.80, blue: 0.48)
        case .scored(_, .preliminary): Color(red: 0.96, green: 0.72, blue: 0.28)
        case .estimated, .notMeasured: Color.white.opacity(0.75)
        }
        Text(TVSmartStreamSelection.scoreText(summary))
            .font(.system(size: fontSize, weight: .bold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(tint.opacity(isFocused ? 0.30 : 0.22), in: Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(0.8), lineWidth: 1.5) }
    }
}

private struct TVPlayerPickerPanel<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.system(size: 52, weight: .bold))
                    Text(subtitle).font(.siloBody).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(TVKyroActionStyle())
            }
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        .padding(.vertical, 58)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.09, green: 0.07, blue: 0.09).ignoresSafeArea())
        .foregroundStyle(.white)
        .onExitCommand { dismiss() }
    }
}

private struct TVPlayerFeedRow: View {
    let channel: LiveTVChannel
    let isCurrent: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 22) {
                LiveTVChannelLogo(channel: channel, size: CGSize(width: 92, height: 52), placeholderStyle: .clear)
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                    Text(channel.category).font(.system(size: 20)).opacity(0.7).lineLimit(1)
                }
                Spacer()
                if isCurrent { Image(systemName: "dot.radiowaves.left.and.right").accessibilityLabel("Playing") }
            }
        }
        .buttonStyle(TVKyroRowStyle(minHeight: 74, isSelected: isCurrent))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
#endif
