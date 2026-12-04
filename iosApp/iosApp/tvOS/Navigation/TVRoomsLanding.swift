#if os(tvOS)
import SwiftUI

enum TVRoomsPage: Hashable {
    case liveTV
    case sports
    case forYou
    case calendar
    case category(TVLibraryTabType)
    case library(id: Int, videoCategory: TVLibraryTabType?)
    case librarySection(id: Int, videoCategory: TVLibraryTabType?, section: TVLibraryPill)
}

/// Only one lightweight identity per room. Storing these outside the focus graph
/// avoids retaining a heavy page or invalidating the shell on every swipe.
@MainActor
final class TVRoomFocusMemory {
    private var targets: [TVRoom: TVRoomAction] = [:]

    subscript(room: TVRoom) -> TVRoomAction? {
        get { targets[room] }
        set { targets[room] = newValue }
    }

    func clear() { targets.removeAll() }
}

struct TVRoomsLanding: View {
    let room: TVRoom
    let libraries: [Library]
    let memory: TVRoomFocusMemory
    let focusRequest: Int
    let returnRequest: Int
    let menuOwnsFocus: Bool

    @Environment(AudioPlaybackStore.self) private var audioStore

    var body: some View {
        TVRoomsShelfPage(
            title: room.rawValue,
            subtitle: subtitle,
            shelves: shelves,
            room: room,
            memory: memory,
            focusRequest: focusRequest,
            returnRequest: returnRequest,
            menuOwnsFocus: menuOwnsFocus
        )
    }

    private var subtitle: String {
        switch room {
        case .home: return ""
        case .watch: return "Movies, series and your connected libraries."
        case .live: return "On now, in the guide, and on the schedule."
        case .listen: return "Audiobooks from your connected server."
        }
    }

    private var shelves: [TVRoomShelf] {
        switch room {
        case .home:
            return []
        case .watch:
            let video = libraries.filter { TVLibraryTabType.movies.matches($0) || TVLibraryTabType.series.matches($0) }
            let categories: [TVLibraryTabType] = [.movies, .series]
            let browse = categories.filter { type in video.contains(where: type.matches) }.map {
                TVRoomCard($0.title, $0.systemImage, .tvRoomsPage(.category($0)))
            }
            var discovery = [
                TVRoomCard("For You", "sparkles", .tvRoomsPage(.forYou)),
                TVRoomCard("Calendar", "calendar", .tvRoomsPage(.calendar))
            ]
            if RequestsFeatureStore.shared.isEnabled {
                discovery.append(TVRoomCard("Requests", "inbox", .requestsHub))
            }
            return [
                TVRoomShelf("Explore", browse + discovery),
                TVRoomShelf("Saved & Recent", [
                    TVRoomCard("Watchlist", "bookmark", .watchlist),
                    TVRoomCard("Favorites", "heart", .favorites),
                    TVRoomCard("My Collections", "square.stack.3d.up", .collections),
                    TVRoomCard("History", "clock.arrow.circlepath", .history)
                ]),
                TVRoomShelf("Your Video Libraries", video.map { TVRoomCard.library($0) })
            ]
        case .live:
            return [TVRoomShelf("Live & Upcoming", [
                TVRoomCard("Live TV", "tv", .tvRoomsPage(.liveTV)),
                TVRoomCard("Sports Hub", "sportscourt", .tvRoomsPage(.sports))
            ])]
        case .listen:
            let books = libraries.filter(TVLibraryTabType.audiobooks.matches)
            let active = audioStore.player.hasActiveSession
            return [
                TVRoomShelf("Continue Listening", active ? [
                    TVRoomCard(title: "Now Playing", icon: "waveform", action: .nowPlaying)
                ] : []),
                TVRoomShelf("Audiobooks", books.map { TVRoomCard.library($0, icon: "book.closed") })
            ]
        }
    }
}

struct TVRoomsDestination: View {
    let page: TVRoomsPage
    let libraries: [Library]
    let profileID: String?

    @Environment(AppRouter.self) private var router

    var body: some View {
        switch page {
        case .liveTV:
            TVLiveTVRootView(
                service: .shared, profileID: profileID, focusRequest: 1,
                isTopMenuFocused: false, onTopMenuFocusRequest: { router.goBack() }
            )
        case .sports:
            TVSportsHubView(service: .shared, focusRequest: 1, isTopMenuFocused: false)
        case .forYou:
            RecommendationsView(focusRequest: 1, isTopMenuFocused: false)
        case .calendar:
            CalendarView(focusRequest: 1, isTopMenuFocused: false)
        case .category(let type):
            let matches = libraries.filter(type.matches)
            TVRoomsShelfPage(
                title: type.title,
                subtitle: "Choose a library.",
                shelves: [TVRoomShelf("Your Libraries", matches.map { TVRoomCard.library($0, scope: type) })]
            )
        case .library(let id, let category):
            if let library = libraries.first(where: { $0.id == id }) {
                TVRoomsShelfPage(
                    title: library.name,
                    subtitle: category?.title,
                    shelves: [TVRoomShelf("Explore this Library",
                        [TVLibraryPill.recommended, .browse, .collections].map {
                            TVRoomCard(
                                $0.title, $0.systemImage,
                                .tvRoomsPage(.librarySection(id: id, videoCategory: category, section: $0))
                            )
                        }
                    )]
                )
            } else {
                unavailable
            }
        case .librarySection(let id, let category, let section):
            if let library = libraries.first(where: { $0.id == id }),
               let type = category ?? TVLibraryTabType.allCases.first(where: { $0.matches(library) }) {
                TVLibraryTypeTabView(
                    type: type,
                    activeLibrary: library,
                    selectedPill: .constant(section),
                    scopesMixedLibraries: category != nil,
                    focusRequest: 1,
                    restoresPushedDetailFocus: true
                )
            } else {
                unavailable
            }
        }
    }

    private var unavailable: some View {
        TVRoomsShelfPage(title: "Library unavailable",
                         subtitle: "This library is no longer visible to the active profile.",
                         shelves: [])
    }
}

private struct TVRoomShelf: Identifiable {
    let title: String
    let cards: [TVRoomCard]
    var id: String { title }

    init(_ title: String, _ cards: [TVRoomCard]) {
        self.title = title
        self.cards = cards
    }
}

enum TVRoomAction: Hashable {
    case push(Route)
    case nowPlaying
}

private struct TVRoomCard: Identifiable {
    let title: String
    let icon: String
    let action: TVRoomAction
    var id: TVRoomAction { action }

    init(_ title: String, _ icon: String, _ route: Route) {
        self.init(title: title, icon: icon, action: .push(route))
    }

    init(title: String, icon: String, action: TVRoomAction) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    static func library(_ library: Library, scope: TVLibraryTabType? = nil, icon: String? = nil) -> Self {
        Self(library.name, icon ?? scope?.systemImage ?? library.navigationIcon,
             .tvRoomsPage(.library(id: library.id, videoCategory: scope)))
    }
}

private struct TVRoomsShelfPage: View {
    let title: String
    let subtitle: String?
    let shelves: [TVRoomShelf]
    var room: TVRoom?
    var memory: TVRoomFocusMemory?
    var focusRequest = 0
    var returnRequest = 0
    var menuOwnsFocus = false

    @Environment(AppRouter.self) private var router
    @Environment(AudioPlaybackStore.self) private var audioStore
    @FocusState private var focusedCard: TVRoomAction?
    @State private var lastCard: TVRoomAction?
    @State private var depth: Int?
    @State private var pendingRestore: Task<Void, Never>?

    var body: some View {
        let cards = shelves.flatMap(\.cards).map(\.id)
        let preferred = TVRoomEntryFocus.target(remembered: rememberedCard, available: cards)
        ZStack {
            TVKyroAmbientBackdrop()
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 62, weight: .heavy))
                        .foregroundStyle(Color.siloOnSurface)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 27))
                            .foregroundStyle(Color.siloSecondaryText)
                    }
                }
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)

                if let preferred {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 16) {
                                ForEach(shelves.filter { !$0.cards.isEmpty }) { shelf in
                                    shelfView(shelf)
                                }
                            }
                            .padding(.bottom, 32)
                        }
                        .defaultFocus($focusedCard, preferred, priority: .userInitiated)
                        .focusSection()
                        .onChange(of: focusRequest, initial: true) {
                            if room != nil && focusRequest > 0 { restore(preferred, at: 0, with: proxy) }
                        }
                        .onChange(of: returnRequest) {
                            if room != nil { restore(preferred, at: 0, with: proxy) }
                        }
                        .onChange(of: router.path.count) { oldDepth, newDepth in
                            if room == nil, let depth, newDepth == depth, oldDepth > depth,
                               let lastCard, cards.contains(lastCard) {
                                restore(lastCard, at: depth, with: proxy)
                            }
                        }
                    }
                } else {
                    EmptyStateView(
                        icon: room == .listen ? "headphones" : "square.stack",
                        title: room == .listen ? "No audio libraries" : "Nothing to browse",
                        subtitle: room == .listen ? "Audiobook libraries shared with this profile will appear here." : nil
                    )
                    .tvPageFocusOwner(focusRequest: focusRequest, isTopMenuFocused: menuOwnsFocus,
                                      accessibilityLabel: room == .listen ? "No audio libraries" : "Nothing to browse")
                }
            }
            .padding(.top, room == nil ? 48 : TVTopMenuLayout.contentTopInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { if depth == nil { depth = router.path.count } }
        .onDisappear { pendingRestore?.cancel() }
        .onChange(of: menuOwnsFocus) { if menuOwnsFocus { pendingRestore?.cancel() } }
        .onChange(of: focusedCard) {
            guard let focusedCard else { return }
            lastCard = focusedCard
            if let room { memory?[room] = focusedCard }
        }
    }

    private var rememberedCard: TVRoomAction? {
        if let room { return memory?[room] ?? lastCard }
        return lastCard
    }

    private func shelfView(_ shelf: TVRoomShelf) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(shelf.title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color.siloOnSurface)
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 20) {
                    ForEach(shelf.cards) { card in
                        Button {
                            lastCard = card.id
                            if let room { memory?[room] = card.id }
                            switch card.action {
                            case .push(let route): router.navigate(to: route)
                            case .nowPlaying: audioStore.showFullPlayer()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: card.icon)
                                    .font(.system(size: 31, weight: .medium))
                                    .accessibilityHidden(true)
                                Text(card.title)
                                    .font(.system(size: 26, weight: .semibold))
                                    .lineLimit(2)
                            }
                            .padding(18)
                            .frame(width: 282, height: 128, alignment: .bottomLeading)
                        }
                        .buttonStyle(TVRoomCardStyle())
                        .focused($focusedCard, equals: card.id)
                        .id(card.id)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            }
        }
    }

    private func restore(_ target: TVRoomAction, at depth: Int, with proxy: ScrollViewProxy) {
        pendingRestore?.cancel()
        guard !menuOwnsFocus, router.path.count == depth else { return }
        let previousFocus = focusedCard
        proxy.scrollTo(target)
        pendingRestore = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, router.path.count == depth,
                  focusedCard == nil || focusedCard == previousFocus else { return }
            focusedCard = target
        }
    }
}

private struct TVRoomCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Card(configuration: configuration)
    }

    private struct Card: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18) }

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? Color.siloBackground : Color.siloOnSurface)
                .background(isFocused ? Color.white : Color.siloSurface, in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(isFocused ? 1 : 0.15), lineWidth: isFocused ? 3 : 1)
                }
                .contentShape(shape)
                .scaleEffect(isFocused && !reduceMotion ? 1.035 : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .focusEffectDisabled()
                .tvDisabledAppearance()
        }
    }
}
#endif
