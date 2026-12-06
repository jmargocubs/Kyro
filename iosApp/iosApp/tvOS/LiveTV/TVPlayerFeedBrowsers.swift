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

struct TVPlayerAlternateFeeds: View {
    let current: LiveTVChannel
    let channels: [LiveTVChannel]
    let service: LiveTVService
    let onTune: (LiveTVChannel) -> Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TVSmartStreamSelection.expandedAlternatesKey) private var showTen = false
    @State private var feeds: [LiveTVChannel] = []
    @State private var isLoading = true
    @State private var selection: String?
    @State private var notice: String?

    private var limit: Int {
        showTen ? TVSmartStreamSelection.expandedAlternateLimit : TVSmartStreamSelection.defaultAlternateLimit
    }

    var body: some View {
        TVPlayerPickerPanel(title: "Alternate Feeds", subtitle: "Playing · " + current.name) {
            VStack(alignment: .leading, spacing: 18) {
                if isLoading { ProgressView("Checking the guide…") }
                else if feeds.isEmpty { Text("No confirmed feeds for what’s playing now.") }
                else { Text("Confirmed feeds for this event or program. Select to switch.") }
                if let notice { Text(notice).foregroundStyle(KyroTheme.accentInk) }
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(feeds) { channel in
                            TVPlayerFeedRow(channel: channel, isCurrent: false) { selection = channel.id }
                        }
                    }
                    .padding(14)
                }
                .frame(maxWidth: 1050)
                .focusSection()
            }
        }
        .task {
            feeds = await service.tvAlternateFeeds(for: current, among: channels, limit: limit)
            if !Task.isCancelled { isLoading = false }
        }
        .task(id: selection) {
            guard let requested = selection else { return }
            notice = "Checking this feed…"
            // An airing can change while this cover is open. Check again before the only tune.
            let latest = await service.tvAlternateFeeds(for: current, among: channels, limit: limit)
            guard !Task.isCancelled else { return }
            if let match = latest.first(where: { $0.id == requested }), onTune(match) { dismiss() }
            else { notice = "That feed is no longer confirmed. Choose another feed."; feeds = latest }
            selection = nil
        }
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
