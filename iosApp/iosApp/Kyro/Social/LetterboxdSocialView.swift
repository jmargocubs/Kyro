import SwiftUI
import ImageIO

struct LetterboxdSocialView: View {
    let router: AppRouter?
    @State private var store = LetterboxdSocialStore.shared
    @State private var member: String?
    @State private var mode = Mode.activity
    @State private var managesMembers = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Mode: String, CaseIterable, Identifiable {
        case activity = "Activity", watched = "Watched", popular = "Popular", topRated = "Top Rated"
        var id: Self { self }
    }

    private var filtered: [LetterboxdActivity] {
        store.activity.filter { member == nil || $0.member == member }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header
                if !store.members.isEmpty {
                    filters
                    feed
                }
            }
            .padding(SiloTheme.safePadding)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Color.siloBackground.ignoresSafeArea())
        .refreshable { await store.refresh() }
        .task { await store.refreshIfNeeded() }
        .onChange(of: store.isBackgrounded) { _, backgrounded in
            if !backgrounded { Task { await store.refreshIfNeeded() } }
        }
        .navigationTitle("Social")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $managesMembers, onDismiss: {
            if let member, !store.members.contains(member) { self.member = nil }
            Task { await store.refreshIfNeeded() }
        }) {
            LetterboxdMemberManager(store: store)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("LETTERBOXD", systemImage: "person.2.fill")
                .font(.caption.weight(.semibold))
                .tracking(2)
                .foregroundStyle(Color.siloSecondaryText)
            Text("What they’re watching").font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Recent public film activity from your selected members.")
                .font(.subheadline)
                .foregroundStyle(Color.siloSecondaryText)
            if store.members.isEmpty {
                Button("Add Selected Members", systemImage: "person.badge.plus") { managesMembers = true }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            } else {
                HStack {
                    Button("Manage Members", systemImage: "person.2") { managesMembers = true }
                    Spacer()
                    Button("Refresh Letterboxd", systemImage: "arrow.clockwise") {
                        Task { await store.refresh() }
                    }
                    .labelStyle(.iconOnly)
                    .disabled(store.isRefreshing)
                }
                .buttonStyle(.bordered)
                .font(.subheadline)
            }
        }
        .padding(.vertical, 8)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                Picker("Member", selection: $member) {
                    Text("All Selected Members").tag(nil as String?)
                    ForEach(store.members, id: \.self) { name in Text("@\(name)").tag(Optional(name)) }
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
            Picker("Activity view", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .modifier(LetterboxdModePickerStyle(useMenu: dynamicTypeSize.isAccessibilitySize))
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
        case .activity, .watched:
            let entries = mode == .watched
                ? filtered.filter { $0.watched != nil }.sorted {
                    ($0.watched ?? .distantPast, $0.published, $0.id) >
                    ($1.watched ?? .distantPast, $1.published, $1.id)
                }
                : filtered
            if entries.isEmpty { emptyFeed }
            ForEach(entries) { entry in
                NavigationLink { [entryID = entry.id] in
                    LetterboxdEntryDestination(entryID: entryID, router: router)
                } label: {
                    LetterboxdActivityCard(entry: entry, summary: nil)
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
                    LetterboxdEntryDestination(entryID: entryID, router: router)
                } label: {
                    LetterboxdActivityCard(entry: film.entry, summary: film)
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

private struct LetterboxdModePickerStyle: ViewModifier {
    let useMenu: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if useMenu { content.pickerStyle(.menu) }
        else { content.pickerStyle(.segmented) }
    }
}

private struct LetterboxdMemberManager: View {
    let store: LetterboxdSocialStore
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var inputError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Letterboxd username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("Add Member", systemImage: "person.badge.plus", action: add)
                        .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let inputError { Text(inputError).font(.footnote).foregroundStyle(.red) }
                } footer: {
                    Text("Select up to 24 public members by username. Kyro doesn’t sign in to Letterboxd or sync your Following list.")
                }
                Section("Selected Members") {
                    if store.members.isEmpty { Text("No members added").foregroundStyle(.secondary) }
                    ForEach(store.members, id: \.self) { name in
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
            }
            .navigationTitle("Selected Members")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func add() {
        inputError = store.add(username)
        if inputError == nil { username = "" }
    }
}

private struct LetterboxdActivityCard: View {
    let entry: LetterboxdActivity
    let summary: LetterboxdFilmSummary?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            LetterboxdPoster(url: entry.poster, width: 66)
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
                    if entry.review != nil {
                        Label("Written review", systemImage: "text.quote")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(Color.siloSecondaryText)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct LetterboxdEntryByline: View {
    let entry: LetterboxdActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(entry.displayName).font(.subheadline.weight(.medium))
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
    let router: AppRouter?
    @State private var store = LetterboxdSocialStore.shared

    var body: some View {
        if let entry = store.activity.first(where: { $0.id == entryID }) {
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
    @State private var isLookingUp = false
    @State private var lookupFailed = false
    @State private var showsReview = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 18) {
                    LetterboxdPoster(url: entry.poster, width: 102)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        if let year = entry.year { Text(String(year)).foregroundStyle(.secondary) }
                        LetterboxdEntryByline(entry: entry)
                    }
                }
                if let review = entry.review, store.members.contains(entry.member) {
                    DisclosureGroup("Read Review", isExpanded: $showsReview) {
                        Text(verbatim: review).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }
                Link(destination: entry.link) { Label("Original Entry", systemImage: "arrow.up.right.square") }
                if let router, let id = entry.tmdbID { libraryAction(router: router, id: id) }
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
        .background(Color.siloBackground.ignoresSafeArea())
        .navigationTitle("Letterboxd")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: KyroSidebarNavigator.currentOwner) { await lookUp() }
    }

    @ViewBuilder private func libraryAction(router: AppRouter, id: Int) -> some View {
        if isLookingUp {
            ProgressView("Checking Silo library…").font(.footnote)
        } else if let contentID = libraryContentID {
            Button {
                router.navigate(to: .itemDetail(contentId: contentID))
            } label: { Label("In Library · Open Movie", systemImage: "play.rectangle") }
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
        lookupFailed = false
        guard router != nil, let id = entry.tmdbID else { return }
        isLookingUp = true
        defer { isLookingUp = false }
        let owner = KyroSidebarNavigator.currentOwner
        let result = try? await SiloAPI.shared.requestsDetail(mediaType: .movie, tmdbId: id)
        guard !Task.isCancelled, owner == KyroSidebarNavigator.currentOwner else { return }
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
            guard !Task.isCancelled, owner == KyroSidebarNavigator.currentOwner else { return }
            let detail = try? await SiloAPI.shared.itemDetail(contentId: candidate.contentId)
            guard !Task.isCancelled, owner == KyroSidebarNavigator.currentOwner else { return }
            if detail?.tmdbId.flatMap(Int.init) == id {
                libraryContentID = candidate.contentId
                return
            }
        }
        lookupFailed = true
    }
}

private struct LetterboxdPoster: View {
    let url: URL?
    let width: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url, let thumbnail = await Self.thumbnail(from: url), !Task.isCancelled else { return }
            image = UIImage(cgImage: thumbnail)
        }
    }

    private nonisolated static func thumbnail(from url: URL) async -> CGImage? {
        guard let bytes = try? await LetterboxdFeed.posterData(url), !Task.isCancelled,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 480
        ] as CFDictionary)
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
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}
