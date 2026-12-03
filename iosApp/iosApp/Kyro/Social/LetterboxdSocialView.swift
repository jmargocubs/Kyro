import SwiftUI
import ImageIO

struct LetterboxdSocialView: View {
    let router: AppRouter?
    @State private var store = LetterboxdSocialStore.shared
    @State private var member: String?
    @State private var mode = Mode.activity
    @State private var managesMembers = false
    @Environment(\.kyroShellHeader) private var shellHeader

    private enum Mode: String, CaseIterable, Identifiable {
        case activity = "Activity", reviews = "Reviews", watched = "Watched", popular = "Popular", topRated = "Top Rated"
        var id: Self { self }
    }

    private var filtered: [LetterboxdActivity] {
        store.activity.filter { member == nil || $0.member == member }
    }

    var body: some View {
        let members = store.members
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header
                if store.settings.enabled && !members.isEmpty {
                    filters
                    feed
                }
            }
            .padding(.horizontal, SiloTheme.padding)
            .padding(.top, SiloTheme.smallPadding)
            .padding(.bottom, SiloTheme.padding)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .siloPageBackground(feature: true)
        .tint(KyroTheme.shellTint)
        .refreshable { await store.refresh() }
        .task(id: RefreshKey(scope: store.scope, members: members, enabled: store.settings.enabled,
                             backgrounded: store.isBackgrounded)) { await store.refreshIfNeeded() }
        .onChange(of: store.scope) { _, _ in
            member = nil
            mode = .activity
            managesMembers = false
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let shellHeader { Color.clear.frame(height: shellHeader.runway) }
        }
        .toolbar(shellHeader == nil ? .visible : .hidden, for: .navigationBar)
        .navigationTitle("Social")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $managesMembers, onDismiss: {
            if let member, !store.members.contains(member) { self.member = nil }
        }) {
            NavigationStack {
                LetterboxdIntegrationSettings(router: router, showsBrowse: false, showsDone: true)
            }
        }
    }

    private struct RefreshKey: Equatable {
        let scope: LetterboxdScope
        let members: [String]
        let enabled: Bool
        let backgrounded: Bool
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LetterboxdBrandLink()
                Spacer(minLength: 8)
                Button("Letterboxd Settings", systemImage: "gearshape") { managesMembers = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
            }
            if shellHeader != nil { Text("Social").font(.title.bold()).accessibilityAddTraits(.isHeader) }
            if !store.settings.enabled {
                Text("Enable Social in Letterboxd settings to browse public activity.")
                    .foregroundStyle(Color.siloSecondaryText)
            } else if store.members.isEmpty {
                Button("Add Members", systemImage: "person.badge.plus") { managesMembers = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                Picker("Member", selection: $member) {
                    Text("All Selected Members").tag(nil as String?)
                    ForEach(store.members, id: \.self) { name in
                        Text(name == store.settings.ownUsername ? "My Activity (@\(name))" : "@\(name)").tag(Optional(name))
                    }
                }
            } label: {
                Label(member.map { "@\($0)" } ?? "All Selected Members", systemImage: "person.crop.circle")
                    .font(.subheadline.weight(.semibold))
            }
            if let member {
                if let name = filtered.first?.displayName, name != member {
                    Text(name).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                }
                if let url = URL(string: "https://letterboxd.com/\(member)/") {
                    Link("Member profile on Letterboxd", destination: url).font(.caption)
                }
            }
            HStack {
                Picker("Activity view", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                Spacer()
                Button("Refresh Letterboxd", systemImage: "arrow.clockwise") {
                    Task { await store.refresh() }
                }
                .labelStyle(.iconOnly)
                .disabled(store.isRefreshing)
            }
        }
    }

    @ViewBuilder private var feed: some View {
        let failed = store.members.filter { name in
            store.issues[name] != nil && (member == nil || member == name)
        }
        if store.isRefreshing { ProgressView("Refreshing Letterboxd…").padding(.vertical, 8) }
        ForEach(failed, id: \.self) { name in
            Label("@\(name): \(store.issues[name] ?? "")", systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(Color.siloSecondaryText)
        }
        switch mode {
        case .activity, .reviews, .watched:
            let entries = mode == .watched
                ? filtered.filter { $0.watched != nil }.sorted {
                    ($0.watched ?? .distantPast, $0.published, $0.id) >
                    ($1.watched ?? .distantPast, $1.published, $1.id)
                }
                : filtered.filter { mode != .reviews || $0.review != nil }
            if entries.isEmpty { emptyFeed }
            ForEach(entries) { entry in
                NavigationLink { [entryID = entry.id] in
                    LetterboxdEntryDestination(entryID: entryID, scope: store.scope, router: router)
                } label: {
                    LetterboxdActivityCard(entry: entry, summary: nil, fallbackPoster: store.posterFallbacks[entry.filmKey])
                }
                .buttonStyle(.plain)
            }
        case .popular, .topRated:
            let ranked = rankedFilms
            Text("Based on recent public entries, with one rating per member.")
                .font(.footnote)
                .foregroundStyle(Color.siloSecondaryText)
            if ranked.isEmpty { emptyFeed }
            ForEach(ranked) { film in
                NavigationLink { [entryID = film.entry.id] in
                    LetterboxdEntryDestination(entryID: entryID, scope: store.scope, router: router)
                } label: {
                    LetterboxdActivityCard(entry: film.entry, summary: film, fallbackPoster: store.posterFallbacks[film.entry.filmKey])
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var emptyFeed: some View {
        if !store.isRefreshing {
            ContentUnavailableView("No Activity to Show", systemImage: "film",
                                   description: Text("Try another view, select a different member, or pull to refresh."))
        }
    }

    private var rankedFilms: [LetterboxdFilmSummary] {
        LetterboxdFilmSummary.summarize(filtered)
            .filter { mode != .topRated || $0.average != nil }
            .sorted {
                if mode == .topRated, $0.average != $1.average { return ($0.average ?? 0) > ($1.average ?? 0) }
                if $0.members != $1.members { return $0.members > $1.members }
                return $0.id < $1.id
            }
    }
}

struct LetterboxdIntegrationSettings: View {
    var router: AppRouter? = nil
    var showsBrowse = true
    var showsDone = false
    @State private var store = LetterboxdSocialStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var inputError: String?
    @State private var own = ""
    @State private var ownError: String?

    var body: some View {
        Form {
                Section {
                    Toggle("Enable Social", isOn: Binding(get: { store.settings.enabled },
                        set: { value in store.update { $0.enabled = value } }))
                    if showsBrowse && store.settings.enabled {
                        NavigationLink("Open Social") { LetterboxdSocialView(router: router) }
                    }
                    LetterboxdBrandLink()
                } header: {
                    Text("Public RSS")
                } footer: {
                    Text("Kyro reads recent public activity directly from Letterboxd. This does not sign you in, sync Following, or access private activity. Authenticated account connections are not available. These settings are local to this build and Kyro profile, or to guest mode.")
                }
                .kyroSettingsRowSurface()
                if store.scope != .guest && !store.scope.isTransient && KyroUnifiedNavigation.isActive {
                    Section {
                        Picker("Sidebar Placement", selection: Binding(get: { store.settings.sidebarPlacement },
                            set: { value in store.update { $0.sidebarPlacement = value } })) {
                            ForEach(LetterboxdSettings.SidebarPlacement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Picker("Tab Bar Placement", selection: Binding(get: { store.settings.tabSlot },
                            set: { value in store.update { $0.tabSlot = value } })) {
                            Text("Not Pinned").tag(nil as Int?)
                            ForEach(1...KyroPrimaryTabs.limit, id: \.self) { slot in
                                Text("Position \(slot + 1)").tag(Optional(slot))
                            }
                        }
                    } header: {
                        Text("Navigation")
                    } footer: {
                        Text("Home stays first. When the bar is full, Social temporarily takes the selected position; the previous tab is restored when you unpin or disable Social. With fewer tabs, Social uses the nearest available position.")
                    }
                    .kyroSettingsRowSurface()
                    .disabled(!store.settings.enabled)
                }
                Section("My Public Activity") {
                    TextField("Your username or profile URL", text: $own)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveOwn)
                    Button("Save My Username", action: saveOwn)
                    if store.settings.ownUsername != nil {
                        Button("Clear My Username", role: .destructive) { own = ""; saveOwn() }
                    }
                    if let ownError { Text(ownError).font(.footnote).foregroundStyle(.red) }
                }
                .kyroSettingsRowSurface()
                Section {
                    TextField("Usernames or profile URLs", text: $username, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("Add Members", systemImage: "person.badge.plus", action: add)
                        .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let inputError { Text(inputError).font(.footnote).foregroundStyle(.red) }
                } footer: {
                    Text("Paste multiple usernames or public profile URLs separated by spaces, commas, or new lines. The limit is 24, including your own username.")
                }
                .kyroSettingsRowSurface()
                Section("Selected Members") {
                    if store.settings.members.isEmpty { Text("No members added").foregroundStyle(.secondary) }
                    ForEach(store.settings.members, id: \.self) { name in
                        LabeledContent {
                            Button("Remove @\(name)", systemImage: "minus.circle", role: .destructive) {
                                store.remove(name)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        } label: {
                            Text("@\(name)")
                            if let issue = store.issues[name] {
                                Text(issue).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .kyroSettingsRowSurface()
        }
        .formStyle(.grouped)
        .settingsListChrome()
        .tint(KyroTheme.shellTint)
        .disabled(store.scope.isTransient)
        .navigationTitle("Letterboxd")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onChange(of: store.scope, initial: true) { _, _ in
            own = store.settings.ownUsername ?? ""
            username = ""
            inputError = nil
            ownError = nil
        }
    }

    private func add() {
        inputError = store.add(username)
        if inputError == nil { username = "" }
    }

    private func saveOwn() {
        ownError = store.setOwnUsername(own)
        if ownError == nil { own = store.settings.ownUsername ?? "" }
    }
}

private struct LetterboxdActivityCard: View {
    let entry: LetterboxdActivity
    let summary: LetterboxdFilmSummary?
    let fallbackPoster: URL?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            LetterboxdPoster(url: entry.poster, fallback: fallbackPoster, width: 66)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title).font(.headline)
                if let year = entry.year { Text(String(year)).font(.caption).foregroundStyle(.secondary) }
                if let summary {
                    Text(summary.members == 1 ? "1 member" : "\(summary.members) members")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let average = summary.average {
                        Label(average.formatted(.number.precision(.fractionLength(1))) + " average", systemImage: "star.fill")
                            .font(.caption.weight(.semibold))
                    }
                } else {
                    LetterboxdEntryByline(entry: entry)
                    if let review = entry.review {
                        if entry.containsSpoilers {
                            Label("Review contains spoilers", systemImage: "eye.slash")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: review)
                                .font(.subheadline)
                                .foregroundStyle(Color.siloOnSurface)
                                .lineLimit(4)
                                .padding(.top, 3)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(Color.siloSecondaryText)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(LetterboxdCardSurface(cornerRadius: 16))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct LetterboxdEntryByline: View {
    let entry: LetterboxdActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                LetterboxdMemberAvatar(entry: entry)
                Text(entry.displayName).font(.subheadline.weight(.medium))
            }
            if let rating = entry.rating {
                let halves = Int((rating * 2).rounded())
                HStack(spacing: 3) {
                    ForEach(0..<5) { index in
                        Image(systemName: halves >= (index + 1) * 2 ? "star.fill"
                              : halves == index * 2 + 1 ? "star.leadinghalf.filled" : "star")
                    }
                }
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(rating.formatted()) out of 5 stars")
            }
            if let watched = entry.watched {
                Text("Watched \(watched.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)))")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Posted \(entry.published.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if entry.rewatched {
                Label("Rewatch", systemImage: "arrow.counterclockwise").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct LetterboxdEntryDestination: View {
    let entryID: String
    let scope: LetterboxdScope
    let router: AppRouter?
    @State private var store = LetterboxdSocialStore.shared

    var body: some View {
        if scope == store.scope, store.settings.enabled,
           let entry = store.activity.first(where: { $0.id == entryID }) {
            LetterboxdEntryView(entry: entry, router: router)
        } else if store.isRefreshing {
            ProgressView("Refreshing Letterboxd…")
        } else {
            ContentUnavailableView("Entry Unavailable", systemImage: "film",
                                   description: Text("Return to Social to refresh recent activity."))
        }
    }
}

private struct LetterboxdEntryView: View {
    let entry: LetterboxdActivity
    let router: AppRouter?
    @State private var store = LetterboxdSocialStore.shared
    @State private var movie: RequestMediaDetail?
    @State private var libraryContentID: String?
    @State private var libraryPoster: String?
    @State private var isLookingUp = false
    @State private var lookupFailed = false
    @State private var showsReview = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 18) {
                    LetterboxdPoster(url: entry.poster, fallback: store.posterFallbacks[entry.filmKey],
                                     serverArtwork: libraryPoster ?? RequestImageURL.build(movie?.posterPath, size: .poster),
                                     width: 102)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        if let year = entry.year { Text(String(year)).foregroundStyle(.secondary) }
                        LetterboxdEntryByline(entry: entry)
                    }
                }
                if let review = entry.review, store.members.contains(entry.member) {
                    DisclosureGroup(entry.containsSpoilers ? "Reveal Review with Spoilers" : "Read Review",
                                    isExpanded: $showsReview) {
                        Text(verbatim: review).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }
                Link(destination: entry.link) { Label("Original Entry", systemImage: "arrow.up.right.square") }
                if let router, let id = entry.tmdbID {
                    libraryAction(router: router, id: id)
                } else {
                    Label(router == nil ? "Connect to Silo to check availability" : "No verified film match",
                          systemImage: "film")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let overview = movie?.overview, !overview.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Overview").font(.headline)
                        Text(verbatim: overview).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(SiloTheme.safePadding)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .siloPageBackground(feature: true)
        .tint(KyroTheme.shellTint)
        .navigationTitle("Letterboxd")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.scope) { await lookUp() }
    }

    @ViewBuilder private func libraryAction(router: AppRouter, id: Int) -> some View {
        if isLookingUp {
            ProgressView("Checking Silo library…").font(.footnote)
        } else if let contentID = libraryContentID {
            Label("In Your Library", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
            Button {
                router.navigate(to: .itemDetail(contentId: contentID))
            } label: { Label("Open Movie to Play", systemImage: "play.rectangle") }
                .buttonStyle(.borderedProminent)
        } else if movie?.availability == .missing && RequestsFeatureStore.shared.isEnabled {
            Button {
                router.navigate(to: .requestDetail(mediaType: .movie, tmdbId: id))
            } label: { Label("Not in Library · View Request Options", systemImage: "plus.circle") }
                .buttonStyle(.bordered)
        } else if movie?.availability == .missing {
            Label("Not in Library · Requests Unavailable", systemImage: "film")
                .font(.footnote).foregroundStyle(.secondary)
        } else if lookupFailed || movie != nil {
            Label("Library availability could not be confirmed.", systemImage: "questionmark.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func lookUp() async {
        movie = nil
        libraryContentID = nil
        libraryPoster = nil
        lookupFailed = false
        guard router != nil, store.scope != .guest, let id = entry.tmdbID else { return }
        isLookingUp = true
        defer { isLookingUp = false }
        let scope = store.scope
        let result = try? await SiloAPI.shared.requestsDetail(mediaType: .movie, tmdbId: id)
        guard !Task.isCancelled, scope == store.scope else { return }
        movie = result?.tmdbId == id && result?.mediaType == .movie ? result : nil
        if movie?.availability == .available, let contentID = movie?.libraryContentId {
            libraryContentID = contentID
            return
        }
        guard movie?.availability != .missing else { return }
        // The requests capability may be disabled. Search is only candidate
        // discovery; never open a title without verifying its exact TMDB ID.
        let page = try? await SiloAPI.shared.catalogPage(.search(entry.title, type: "movie", limit: 8))
        let candidates = (page?.response.items ?? []).filter { candidate in
            candidate.type == "movie" && candidate.title.compare(entry.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        for candidate in candidates.prefix(3) {
            guard !Task.isCancelled, scope == store.scope else { return }
            let detail = try? await SiloAPI.shared.itemDetail(contentId: candidate.contentId)
            guard !Task.isCancelled, scope == store.scope else { return }
            if detail?.tmdbId.flatMap(Int.init) == id {
                libraryContentID = candidate.contentId
                libraryPoster = detail?.posterUrl
                return
            }
        }
        lookupFailed = true
    }
}

private struct LetterboxdPoster: View {
    let url: URL?
    var fallback: URL? = nil
    var serverArtwork: String? = nil
    let width: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let serverArtwork {
                AsyncImageView(url: serverArtwork, targetSize: CGSize(width: width, height: width * 1.5),
                               contentMode: .fill)
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: [url, fallback]) {
            image = nil
            let candidates = [url, fallback == url ? nil : fallback].compactMap { $0 }
            for candidate in candidates {
                if let thumbnail = await LetterboxdThumbnail.load(candidate, avatar: false), !Task.isCancelled {
                    image = UIImage(cgImage: thumbnail)
                    break
                }
            }
        }
    }
}

private struct LetterboxdCardSurface: View {
    let cornerRadius: CGFloat
    private let appearance = KyroAppAppearanceStore.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if appearance.selection == .signature {
            shape.fill(KyroSignature.card)
                .overlay(shape.strokeBorder(KyroSignature.border))
        } else {
            shape.fill(.thinMaterial)
        }
    }
}

private enum LetterboxdThumbnail {
    static func load(_ url: URL, avatar: Bool) async -> CGImage? {
        let bytes = try? await (avatar ? LetterboxdFeed.avatarData(url) : LetterboxdFeed.posterData(url))
        guard let bytes, !Task.isCancelled,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: avatar ? 96 : 480
        ] as CFDictionary)
    }
}

private struct LetterboxdMemberAvatar: View {
    let entry: LetterboxdActivity
    @State private var image: UIImage?
    @ScaledMetric(relativeTo: .caption) private var size = 24.0

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                let initials = entry.displayName.split(whereSeparator: { $0.isWhitespace || $0 == "_" })
                    .prefix(2).compactMap(\.first)
                Text(String(initials).uppercased()).font(.caption2.weight(.semibold))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: entry.avatar) {
            image = nil
            if let url = entry.avatar, let thumbnail = await LetterboxdThumbnail.load(url, avatar: true),
               !Task.isCancelled {
                image = UIImage(cgImage: thumbnail)
            }
        }
    }
}

private struct LetterboxdBrandLink: View {
    var body: some View {
        Link(destination: URL(string: "https://letterboxd.com/")!) {
            HStack(spacing: 8) {
                Image("LetterboxdLinkDots").resizable().scaledToFit().frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                Text("Letterboxd").font(.headline)
                Image(systemName: "arrow.up.right").font(.caption2).accessibilityHidden(true)
            }
        }
        .accessibilityHint("Opens letterboxd.com")
    }
}

struct LetterboxdMovieReviews: View {
    let tmdbID: Int
    @State private var store = LetterboxdSocialStore.shared

    var body: some View {
        let entries = store.activity.filter { $0.tmdbID == tmdbID && ($0.review != nil || $0.rating != nil) }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Text("Selected Members on Letterboxd").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        LetterboxdEntryByline(entry: entry)
                        if let review = entry.review {
                            DisclosureGroup("Read Review") {
                                Text(verbatim: review).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                            }
                        }
                        Link("Original Entry", destination: entry.link).font(.footnote)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(LetterboxdCardSurface(cornerRadius: 12))
                }
            }
        }
    }
}
