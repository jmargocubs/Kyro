#if os(tvOS)
import SwiftUI

// Letterboxd on Apple TV reads each chosen member's public RSS feed (letterboxd.com/<name>/rss/).
// There is no official API here, no sign-in and no account action: nothing is posted, logged or
// added to a watchlist from Kyro. Usernames stay in this Apple TV's settings for the Silo profile.

extension LetterboxdScope {
    /// The signed-in server, account and Silo profile on this Apple TV. Nothing is read or saved
    /// without one.
    @MainActor static var currentTV: Self {
        guard let server = ServerRegistry.shared.activeServer,
              let profile = AuthService.shared.profileId,
              AuthService.shared.isLoggedIn else { return .unavailable }
        return .init(serverID: server.id, accountID: AuthService.shared.accountID, profileID: profile,
                     verifiedServerID: server.verifiedServerId)
    }
}

// MARK: - Attribution

/// Letterboxd's three-dot mark and name, at the top of the Letterboxd pages.
struct TVLetterboxdAttribution: View {
    var body: some View {
        HStack(spacing: 12) {
            Image("LetterboxdLinkDots").resizable().scaledToFit().frame(height: 26)
            Text("Letterboxd").font(.system(size: 23, weight: .semibold)).foregroundStyle(KyroTheme.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Letterboxd")
    }
}

// MARK: - Poster

struct TVLetterboxdPoster: View {
    let entry: LetterboxdActivity
    let width: CGFloat
    @State private var store = LetterboxdSocialStore.shared

    var body: some View {
        let url = entry.poster ?? store.posterFallbacks[entry.filmKey]
        ZStack {
            RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.08))
            if let url, let secure = KyroRadioArtworkAddress.secure(url) {
                AsyncImageView(url: secure.absoluteString, targetSize: CGSize(width: width, height: width * 1.5),
                               contentMode: .fill, placeholderStyle: .clear, placeholderSymbol: nil)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "film").font(.system(size: 44)).foregroundStyle(KyroTheme.textSecondary)
                    Text(entry.title).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 12)
                }
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous))
    }
}

/// One logged film: the poster, then who logged it and their rating.
struct TVLetterboxdCard: View {
    let entry: LetterboxdActivity
    var focus: FocusState<String?>.Binding
    let focusID: String
    var width: CGFloat = 230
    var showsMember = true
    let select: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: select) { TVLetterboxdPoster(entry: entry, width: width) }
                .buttonStyle(TVKyroCardFocusStyle(cornerRadius: SiloTheme.cornerRadius))
                .focused(focus, equals: focusID)
                .accessibilityLabel(accessibility)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: 23, weight: .semibold)).foregroundStyle(Color.siloOnSurface)
                Text(byline).font(.system(size: 20)).foregroundStyle(KyroTheme.textSecondary)
            }
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        .frame(width: width, alignment: .leading)
    }

    private var byline: String {
        var parts: [String] = []
        if showsMember { parts.append(entry.displayName) }
        if let rating = entry.rating { parts.append(TVLetterboxdText.stars(rating)) }
        if entry.review != nil { parts.append("Review") }
        return parts.isEmpty ? TVLetterboxdText.when(entry) : parts.joined(separator: " · ")
    }

    private var accessibility: String {
        var parts = [entry.title, entry.year.map(String.init), entry.displayName].compactMap(\.self)
        if let rating = entry.rating { parts.append(TVLetterboxdText.spokenRating(rating)) }
        if entry.review != nil { parts.append("has a review") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Activity page

/// Recent activity of the members chosen for this Silo profile, newest first. A member page shows
/// one member. Selecting a film opens its details, with the Kyro library match.
struct TVLetterboxdPage: View {
    let member: String?

    @Environment(AppRouter.self) private var router
    @State private var store = LetterboxdSocialStore.shared
    @State private var limit = Self.page
    @State private var selected: LetterboxdActivity?
    @FocusState private var focus: String?

    private static let page = 36
    private let columns = Array(repeating: GridItem(.fixed(230), spacing: 44, alignment: .top), count: 6)

    var body: some View {
        TVRadioPushedPage(focusName: "Letterboxd") {
            VStack(alignment: .leading, spacing: 28) {
                TVLetterboxdAttribution()
                TVRadioPageHeader(title: member.map { "@\($0)" } ?? "Friends on Letterboxd",
                                  subtitle: "From public Letterboxd activity feeds. Nothing is posted from Kyro.")
                controls
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            content.padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, entries.first.map { "lb.\($0.id)" } ?? "lb.manage")
        .task(id: store.members) { await store.refreshIfNeeded() }
        .sheet(item: $selected) { entry in
            TVLetterboxdEntryView(entry: entry) { route in
                selected = nil
                router.navigate(to: route)
            }
        }
    }

    private var entries: [LetterboxdActivity] {
        guard store.settings.enabled else { return [] }
        guard let member else { return store.activity }
        return store.activity.filter { $0.member == member }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            if member == nil, store.isInUse {
                ForEach(store.members, id: \.self) { name in
                    Button("@" + name) { router.navigate(to: .kyroTV(.letterboxdMember(name))) }
                        .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 56))
                        .focused($focus, equals: "lb.member." + name)
                }
            }
            Button { Task { await store.refresh() } } label: {
                Label(store.isRefreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 56))
            .disabled(!store.isInUse || store.isRefreshing)
            .focused($focus, equals: "lb.refresh")
            Button { router.navigate(to: .kyroTV(.letterboxdManage)) } label: {
                Label("Manage", systemImage: "person.2")
            }
            .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 56))
            .focused($focus, equals: "lb.manage")
        }
        .focusSection()
    }

    @ViewBuilder
    private var content: some View {
        let entries = entries
        if !store.isInUse {
            TVRadioStatus(symbol: "person.2", title: "Choose whose activity to show",
                          message: "Add Letterboxd usernames in Manage. Kyro reads their public activity feeds; there is no sign-in.",
                          action: ("Manage", { router.navigate(to: .kyroTV(.letterboxdManage)) }))
        } else if entries.isEmpty, store.isRefreshing {
            TVRadioStatus(symbol: "film", title: "Loading activity…", isLoading: true)
        } else if entries.isEmpty {
            TVRadioStatus(symbol: "film", title: "No recent activity",
                          message: issueText ?? "Films these members log on Letterboxd appear here.")
        } else {
            VStack(alignment: .leading, spacing: 24) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                    ForEach(entries.prefix(limit)) { entry in
                        TVLetterboxdCard(entry: entry, focus: $focus, focusID: "lb.\(entry.id)",
                                         showsMember: member == nil) { selected = entry }
                    }
                }
                .focusSection()
                if entries.count > limit {
                    TVRadioShowMore(isLoading: false, action: { limit += Self.page }, focus: $focus)
                }
                if let issueText {
                    Label(issueText, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
        }
    }

    private var issueText: String? {
        let issues = store.issues.filter { member == nil || $0.key == member }
        guard !issues.isEmpty else { return nil }
        return issues.sorted { $0.key < $1.key }.map { "@\($0.key): \($0.value)" }.joined(separator: "\n")
    }
}

// MARK: - Entry details

/// One logged film. Looks the film up in the Silo library by its TMDB ID; a title search only
/// finds candidates, and a candidate opens only when its own TMDB ID matches.
struct TVLetterboxdEntryView: View {
    let entry: LetterboxdActivity
    let open: (Route) -> Void

    @State private var store = LetterboxdSocialStore.shared
    @State private var match: Match = .checking
    @State private var revealsReview = false
    @FocusState private var focus: String?

    enum Match: Equatable {
        case checking
        case library(String)
        case requestable
        case missing
        case unknown
        case noID
    }

    var body: some View {
        HStack(alignment: .top, spacing: 64) {
            TVLetterboxdPoster(entry: entry, width: 380)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    Text([entry.title, entry.year.map { "(\($0))" }].compactMap(\.self).joined(separator: " "))
                        .font(.system(size: 50, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                    HStack(spacing: 18) {
                        Text(entry.displayName).font(.system(size: 27, weight: .semibold)).foregroundStyle(.white)
                        if let rating = entry.rating {
                            Text(TVLetterboxdText.stars(rating)).font(.system(size: 27)).foregroundStyle(KyroTheme.accentInk)
                                .accessibilityLabel(TVLetterboxdText.spokenRating(rating))
                        }
                        Text(TVLetterboxdText.when(entry)).font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
                    }
                    actions.padding(.vertical, 12)
                    review
                    VStack(alignment: .leading, spacing: 4) {
                        Text("via Letterboxd").font(.system(size: 21, weight: .semibold)).foregroundStyle(KyroTheme.textSecondary)
                        Text(TVLetterboxdText.address(entry.link)).font(.system(size: 21)).foregroundStyle(KyroTheme.textSecondary)
                    }
                    .padding(.top, 12)
                    .accessibilityElement(children: .combine)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { TVKyroAmbientBackdrop().ignoresSafeArea() }
        .task(id: entry.id) { await lookUp() }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 20) {
            switch match {
            case .checking:
                ProgressView().padding(.trailing, 8)
                Text("Checking your library…").font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
            case .library(let id):
                Button { open(.itemDetail(contentId: id)) } label: { Label("Open in Kyro", systemImage: "play.rectangle") }
                    .buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused($focus, equals: "open")
            case .requestable:
                if let id = entry.tmdbID {
                    Button { open(.requestDetail(mediaType: .movie, tmdbId: id)) } label: {
                        Label("Not in Library · Request Options", systemImage: "plus.circle")
                    }
                    .buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused($focus, equals: "open")
                }
            case .missing:
                Label("Not in your library", systemImage: "film").font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
            case .unknown:
                Label("Library availability couldn’t be confirmed", systemImage: "questionmark.circle")
                    .font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
            case .noID:
                Label("Letterboxd didn’t identify this film for library matching", systemImage: "questionmark.circle")
                    .font(.system(size: 24)).foregroundStyle(KyroTheme.textSecondary)
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private var review: some View {
        if let text = entry.review {
            if entry.containsSpoilers, !revealsReview {
                Button { revealsReview = true } label: { Label("Reveal Review with Spoilers", systemImage: "eye") }
                    .buttonStyle(TVKyroActionStyle())
                    .focused($focus, equals: "reveal")
            } else {
                Text(verbatim: text)
                    .font(.system(size: 26)).foregroundStyle(.white.opacity(0.92))
                    .frame(maxWidth: 1000, alignment: .leading)
                    .padding(24)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .tvReadableRowFocus(cornerRadius: 20)
            }
        }
    }

    private func lookUp() async {
        guard let id = entry.tmdbID else { match = .noID; return }
        match = .checking
        let scope = store.scope
        let detail = try? await SiloAPI.shared.requestsDetail(mediaType: .movie, tmdbId: id)
        guard !Task.isCancelled, scope == store.scope else { return }
        let movie = detail?.tmdbId == id && detail?.mediaType == .movie ? detail : nil
        if movie?.availability == .available, let content = movie?.libraryContentId {
            match = .library(content); return
        }
        if movie?.availability == .missing {
            match = RequestsFeatureStore.shared.isEnabled ? .requestable : .missing; return
        }
        // Requests may be off on this server. Search only finds candidates; a candidate opens only
        // when its own TMDB ID matches. At most three detail reads.
        let page = try? await SiloAPI.shared.catalogPage(.search(entry.title, type: "movie", limit: 8))
        let candidates = (page?.response.items ?? []).filter {
            $0.type == "movie" && $0.title.compare(entry.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        for candidate in candidates.prefix(3) {
            guard !Task.isCancelled, scope == store.scope else { return }
            let item = try? await SiloAPI.shared.itemDetail(contentId: candidate.contentId)
            if item?.tmdbId.flatMap(Int.init) == id { match = .library(candidate.contentId); return }
        }
        guard !Task.isCancelled else { return }
        match = page == nil ? .unknown : .missing
    }
}

// MARK: - Manage

/// Whose public activity to show, for this Silo profile on this Apple TV.
struct TVLetterboxdManagePage: View {
    @State private var store = LetterboxdSocialStore.shared
    @State private var rows = KyroTVHomeRows.shared
    @State private var newMembers = ""
    @State private var ownName = ""
    @State private var saveMessage: TVLetterboxdNotice?
    @State private var addMessage: TVLetterboxdNotice?
    @State private var removing: String?
    @FocusState private var focus: String?

    var body: some View {
        TVRadioPushedPage(focusName: "LetterboxdManage") {
            VStack(alignment: .leading, spacing: 40) {
                TVLetterboxdAttribution()
                TVRadioPageHeader(title: "Following on Letterboxd",
                                  subtitle: "Kyro reads public Letterboxd activity feeds for the usernames you add. There is no sign-in, nothing is posted, and the usernames stay on this Apple TV for this profile.")
                if store.scope.isTransient {
                    TVRadioStatus(symbol: "person.crop.circle.badge.exclamationmark", title: "Sign in to a Silo profile first",
                                  message: "Letterboxd choices are kept per profile.")
                } else {
                    enable
                    if store.settings.enabled {
                        ownUsername
                        addMembers
                        memberList
                        refreshButton
                        homeRow
                    }
                }
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, "enable")
        .onAppear { ownName = store.settings.ownUsername ?? "" }
        .onChange(of: store.scope) {
            ownName = store.settings.ownUsername ?? ""
            newMembers = ""
            saveMessage = nil
            addMessage = nil
        }
        .task(id: FeedLoad(scope: store.scope, members: store.members, enabled: store.settings.enabled)) {
            await store.refreshIfNeeded()
        }
        .confirmationDialog("Remove @\(removing ?? "")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        )) {
            Button("Remove", role: .destructive) {
                if let removing { store.remove(removing) }
                removing = nil
            }
        }
    }

    private struct FeedLoad: Equatable {
        let scope: LetterboxdScope
        let members: [String]
        let enabled: Bool
    }

    private var enable: some View {
        Button {
            store.update { $0.enabled.toggle() }
        } label: {
            Label(store.settings.enabled ? "Letterboxd Activity: On" : "Letterboxd Activity: Off",
                  systemImage: store.settings.enabled ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(TVKyroChipStyle(isSelected: store.settings.enabled, fontSize: 25, minHeight: 62))
        .focused($focus, equals: "enable")
    }

    private var ownUsername: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your Username (optional)").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
            HStack(spacing: 20) {
                TVRadioFilterField(prompt: "Your Letterboxd username", text: $ownName, focus: $focus, focusID: "own")
                    .onSubmit(saveOwn)
                Button("Save", action: saveOwn).buttonStyle(TVKyroActionStyle())
                    .focused($focus, equals: "own.save")
            }
            .focusSection()
            if let saveMessage { notice(saveMessage) }
            if let name = store.settings.ownUsername { notice(feedNotice(for: name)) }
        }
    }

    private var addMembers: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Members").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
            Text("Usernames or public profile addresses, separated by spaces or commas. Up to \(LetterboxdFeed.memberLimit), including yours.")
                .font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary)
            HStack(spacing: 20) {
                TVRadioFilterField(prompt: "Usernames", text: $newMembers, focus: $focus, focusID: "add")
                    .onSubmit(add)
                Button("Add", action: add).buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused($focus, equals: "add.button")
            }
            .focusSection()
            if let addMessage { notice(addMessage) }
        }
    }

    @ViewBuilder
    private var memberList: some View {
        if !store.settings.members.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Members").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .leading), count: 4),
                          alignment: .leading, spacing: 20) {
                    ForEach(store.settings.members, id: \.self) { name in
                        Button { removing = name } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("@" + name, systemImage: "minus.circle")
                                Label(feedNotice(for: name).message, systemImage: feedNotice(for: name).symbol)
                                    .font(.system(size: 18)).lineLimit(3)
                            }
                        }
                        .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 60))
                        .focused($focus, equals: "member." + name)
                        .accessibilityHint("Removes this member")
                    }
                }
                .focusSection()
            }
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await store.refresh() }
        } label: {
            Label(store.isRefreshing ? "Loading Public Feeds…" : "Refresh Public Feeds", systemImage: "arrow.clockwise")
        }
        .buttonStyle(TVKyroActionStyle())
    }

    private func feedNotice(for name: String) -> TVLetterboxdNotice {
        .feed(store.feedStatus[name], isRefreshing: store.isRefreshing)
    }

    private func notice(_ notice: TVLetterboxdNotice) -> some View {
        Label(notice.message, systemImage: notice.symbol)
            .font(.system(size: 23, weight: notice.kind == .saved ? .semibold : .regular))
            .foregroundStyle(notice.kind == .problem ? KyroTheme.accentInk
                             : notice.kind == .saved ? Color.siloOnSurface : KyroTheme.textSecondary)
    }

    private var homeRow: some View {
        Button { rows.showsLetterboxd.toggle() } label: {
            Label(rows.showsLetterboxd ? "Home Row: On" : "Home Row: Off",
                  systemImage: rows.showsLetterboxd ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(TVKyroChipStyle(isSelected: rows.showsLetterboxd, fontSize: 23, minHeight: 58))
        .focused($focus, equals: "homeRow")
    }

    private func add() {
        if let error = store.add(newMembers) { addMessage = .problem(error) }
        else { addMessage = .saved("Saved on this Apple TV. Checking their public feeds…"); newMembers = "" }
    }

    private func saveOwn() {
        if let error = store.setOwnUsername(ownName) { saveMessage = .problem(error) }
        else {
            ownName = store.settings.ownUsername ?? ""
            saveMessage = .saved(ownName.isEmpty ? "Cleared your saved username." : "Saved @\(ownName) on this Apple TV.")
        }
    }
}

// MARK: - Home, Movies and movie details

/// Home's "Friends on Letterboxd" row: each film once, as last logged. Hidden unless Letterboxd is
/// set up and its Home row is on.
struct TVHomeLetterboxdRow: View {
    static let rowID = "kyro.home.letterboxd"
    let onFocus: (LetterboxdActivity) -> Void

    @Environment(AppRouter.self) private var router
    @State private var store = LetterboxdSocialStore.shared
    @State private var rows = KyroTVHomeRows.shared
    @State private var selected: LetterboxdActivity?
    @FocusState private var focused: String?

    var body: some View {
        if rows.showsLetterboxd, store.isInUse {
            let films = store.recentFilms(limit: 14)
            Group {
                if !films.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Friends on Letterboxd")
                            .font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 40) {
                                ForEach(films) { entry in
                                    TVLetterboxdCard(entry: entry, focus: $focused, focusID: entry.id, width: 200) {
                                        selected = entry
                                    }
                                }
                            }
                            .padding(.vertical, SiloTheme.Skyline.rowBandCardVerticalPadding)
                        }
                        .contentMargins(.horizontal, TVScreenLayout.pageHorizontalInset, for: .scrollContent)
                        .scrollClipDisabled()
                    }
                    .focusSection()
                    .onChange(of: focused) { _, id in
                        guard let entry = films.first(where: { $0.id == id }) else { return }
                        onFocus(entry)
                    }
                } else {
                    Color.clear.frame(height: 0)
                }
            }
            .task(id: store.members) { await store.refreshIfNeeded() }
            .sheet(item: $selected) { entry in
                TVLetterboxdEntryView(entry: entry) { route in
                    selected = nil
                    router.navigate(to: route)
                }
            }
        }
    }
}

extension TVMarqueeContent {
    init(letterboxd entry: LetterboxdActivity) {
        var meta = [entry.displayName]
        if let rating = entry.rating { meta.append(TVLetterboxdText.stars(rating)) }
        meta.append(TVLetterboxdText.when(entry))
        let synopsis = entry.containsSpoilers ? "Review hidden: contains spoilers." : entry.review
        self.init(id: "letterboxd:\(entry.id)", contentId: nil, rowId: TVHomeLetterboxdRow.rowID,
                  eyebrow: "Friends on Letterboxd",
                  title: [entry.title, entry.year.map { "(\($0))" }].compactMap(\.self).joined(separator: " "),
                  logoUrl: nil, badges: [], metaParts: meta,
                  rating: nil, trailingMetaParts: [], runtimeMetaIndex: meta.count, runtimeText: nil,
                  synopsis: synopsis, backdropUrl: nil, backdropThumbhash: nil,
                  fallbackArtworkUrl: nil, fallbackArtworkThumbhash: nil, baseOverlayData: nil,
                  contentRatingBadge: nil, progressUpdatedAt: nil, prefersLastUsedPlaybackMetadata: false,
                  isEpisode: false, protectsEpisodeImages: false, seriesContextId: nil,
                  seriesContextSeasonNumber: nil)
    }
}

/// The Movies library's Friends tab: films the chosen members logged, each once, with how many
/// of them did and their average rating.
struct TVLetterboxdFriendsContent: View {
    var focusRequest = 0
    var isTopMenuFocused = false

    @Environment(AppRouter.self) private var router
    @State private var store = LetterboxdSocialStore.shared
    @State private var selected: LetterboxdActivity?
    @FocusState private var focus: String?

    private let columns = Array(repeating: GridItem(.fixed(230), spacing: 44, alignment: .top), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 16) {
                Text("Films your friends logged on Letterboxd").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                Spacer()
                Button { router.navigate(to: .kyroTV(.letterboxd)) } label: { Label("All Activity", systemImage: "list.bullet") }
                    .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 56))
                    .focused($focus, equals: "lbf.all")
                Button { router.navigate(to: .kyroTV(.letterboxdManage)) } label: { Label("Manage", systemImage: "person.2") }
                    .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 56))
                    .focused($focus, equals: "lbf.manage")
            }
            .focusSection()
            if !store.isInUse {
                TVRadioStatus(symbol: "person.2", title: "Follow friends on Letterboxd",
                              message: "Add Letterboxd usernames to see the films they log. Kyro reads public activity feeds; there is no sign-in.",
                              action: ("Set Up", { router.navigate(to: .kyroTV(.letterboxdManage)) }))
            } else {
                let films = LetterboxdFilmSummary.summarize(store.activity).prefix(60)
                if films.isEmpty {
                    TVRadioStatus(symbol: "film", title: store.isRefreshing ? "Loading activity…" : "No recent activity",
                                  isLoading: store.isRefreshing)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                        ForEach(Array(films)) { film in
                            VStack(alignment: .leading, spacing: 6) {
                                TVLetterboxdCard(entry: film.entry, focus: $focus, focusID: film.id, showsMember: true) {
                                    selected = film.entry
                                }
                                if film.members > 1 {
                                    Text(film.average.map { "\(film.members) friends · \($0.formatted(.number.precision(.fractionLength(1))))★ avg" }
                                         ?? "\(film.members) friends")
                                        .font(.system(size: 19)).foregroundStyle(KyroTheme.accentInk)
                                }
                            }
                        }
                    }
                    .focusSection()
                }
            }
        }
        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        .task(id: store.members) { await store.refreshIfNeeded() }
        // The shell's content hand-down: the first film, else Manage. Never while the bar has focus.
        .onChange(of: focusRequest) { _, _ in
            guard !isTopMenuFocused else { return }
            let first = store.isInUse ? LetterboxdFilmSummary.summarize(store.activity).first?.id : nil
            focus = first ?? "lbf.manage"
        }
        .sheet(item: $selected) { entry in
            TVLetterboxdEntryView(entry: entry) { route in
                selected = nil
                router.navigate(to: route)
            }
        }
    }
}

/// On a movie's detail page: what the chosen members thought of it. Shown only when one of them
/// rated or reviewed this TMDB ID in the activity already loaded; it starts no request of its own
/// beyond the shared, rate-limited refresh.
struct TVLetterboxdMovieOpinions: View {
    let tmdbID: Int
    @State private var store = LetterboxdSocialStore.shared
    @State private var revealed: Set<String> = []

    var body: some View {
        let opinions = store.opinions(onMovie: tmdbID)
        Group {
            if !opinions.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Friends on Letterboxd").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
                        Text(TVLetterboxdText.summary(opinions)).font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 28) {
                            ForEach(opinions) { entry in opinion(entry) }
                        }
                        .padding(.vertical, 16)
                    }
                    .scrollClipDisabled()
                }
                .focusSection()
            }
        }
        .task { if store.isInUse { await store.refreshIfNeeded() } }
    }

    private func opinion(_ entry: LetterboxdActivity) -> some View {
        let hidden = entry.containsSpoilers && !revealed.contains(entry.id)
        return Button {
            if entry.containsSpoilers { revealed.insert(entry.id) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text(entry.displayName).font(.system(size: 24, weight: .semibold))
                    if let rating = entry.rating { Text(TVLetterboxdText.stars(rating)).foregroundStyle(KyroTheme.accentInk) }
                }
                if let review = entry.review {
                    Text(hidden ? "Contains spoilers. Select to reveal." : review)
                        .font(.system(size: 21)).lineLimit(6).multilineTextAlignment(.leading)
                }
                Text("via Letterboxd · " + TVLetterboxdText.when(entry)).font(.system(size: 18))
                    .foregroundStyle(KyroTheme.textSecondary)
            }
            .frame(width: 520, alignment: .leading)
            .padding(24)
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 20))
        .accessibilityLabel([entry.displayName, entry.rating.map(TVLetterboxdText.spokenRating),
                             hidden ? "review contains spoilers" : entry.review].compactMap(\.self).joined(separator: ", "))
    }
}
#endif
