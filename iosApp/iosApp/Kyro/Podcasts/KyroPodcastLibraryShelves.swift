#if os(iOS)
import NukeUI
import SwiftUI

@MainActor @Observable
final class KyroPodcastLibraryLayoutStore {
    static let shared = KyroPodcastLibraryLayoutStore()
    private(set) var layout: PodcastLibraryLayout
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        layout = PodcastLibraryLayout.load(from: defaults)
    }

    func update(_ change: (inout PodcastLibraryLayout) -> Void) {
        var next = layout
        change(&next)
        next.order = PodcastLibraryLayout.normalized(next.order)
        guard next != layout else { return }
        layout = next
        next.save(to: defaults)
    }

    func reset() { update { $0 = PodcastLibraryLayout() } }
}

/// Refresh on grid appearance or when the history/subscriptions change,
/// not for every playback checkpoint.
@MainActor @Observable
final class KyroPodcastMostListenedModel {
    static let shared = KyroPodcastMostListenedModel()
    private(set) var ids: [String] = []

    struct Inputs: Equatable {
        let history: [String]
        let mostRecentStart: Date?
        let subscriptions: [String]

        @MainActor init(library: KyroPodcastLibrary) {
            history = library.history.map(\.id)
            mostRecentStart = history.first.flatMap { library.historyDate(for: $0) }
            subscriptions = library.shows.map(\.id)
        }
    }

    func refresh(library: KyroPodcastLibrary) async {
        let current = Inputs(library: library)
        let subscribed = Set(current.subscriptions)
        let limit = PodcastLibraryShelves.recentLimit
        let report = try? await PodcastActivityStore.shared.report(.all, rankedShowIDs: subscribed, showRankLimit: limit)
        let measured = report?.topShows.map { (id: $0.id, seconds: $0.elapsed) } ?? []
        guard !Task.isCancelled, current == Inputs(library: library) else { return }
        ids = PodcastLibraryShelves.mostListened(measured: measured, history: library.history,
                                                 available: subscribed, limit: limit)
    }
}

struct KyroPodcastLibraryPersonalSections: View {
    let openContinueListening: () -> Void
    private let layout = KyroPodcastLibraryLayoutStore.shared

    var body: some View {
        ForEach(layout.layout.visible) { section in
            switch section {
            case .recent: KyroPodcastMostListenedGrid()
            case .mostListened: KyroPodcastContinueListeningShelf(seeAll: openContinueListening)
            }
        }
    }
}

/// Up to eight subscribed shows, two per row.
private struct KyroPodcastMostListenedGrid: View {
    private let library = KyroPodcastLibrary.shared
    private let mostListened = KyroPodcastMostListenedModel.shared

    var body: some View {
        let inputs = KyroPodcastMostListenedModel.Inputs(library: library)
        let ids = PodcastLibraryShelves.compactShows(ranked: mostListened.ids, subscriptions: inputs.subscriptions)
        if !ids.isEmpty {
            let counts = PodcastLibraryShelves.newCounts(KyroPodcastEpisodePool.newEntries())
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(ids, id: \.self) { id in
                    if let show = library.show(for: id) {
                        NavigationLink { KyroPodcastShowView(initialShow: show, needsPageShelf: true) } label: {
                            KyroPodcastRecentShowCell(show: show, newCount: counts[id] ?? 0)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Most Listened Shows")
            .task(id: inputs) { await mostListened.refresh(library: library) }
        }
    }
}

private struct KyroPodcastRecentShowCell: View {
    let show: PodcastShow
    let newCount: Int

    /// New-episode availability on these cards only. Brighter than the sage
    /// Listened mark, and independent of the crimson brand.
    private static let newEpisodeGreen = Color(hex: "#30D158")

    var body: some View {
        HStack(spacing: 8) {
            KyroPodcastArtwork(url: show.artwork, size: 52, decodeSize: 104)
                .clipShape(.rect(cornerRadius: 6))
            Text(show.title).font(.subheadline.weight(.semibold)).lineLimit(2).allowsTightening(true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if newCount > 0 {
                newEpisodeMark.fixedSize(horizontal: true, vertical: true)
                    .padding(.trailing, 4)
            }
        }
        .frame(height: 52)
        .background(KyroModernStyle.card(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(show.title + (newCount > 0 ? ", \(newCount) new episode" + (newCount == 1 ? "" : "s") : ""))
        .accessibilityHint("Opens the show")
    }

    @ViewBuilder private var newEpisodeMark: some View {
        if newCount > 1 {
            Text(newCount > 99 ? "99+" : "\(newCount)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.black)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Self.newEpisodeGreen, in: Capsule())
        } else {
            Circle().fill(Self.newEpisodeGreen).frame(width: 8, height: 8)
        }
    }
}

private struct KyroPodcastContinueListeningShelf: View {
    let seeAll: () -> Void
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let entries = library.continuing().prefix(12)
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                KyroAudioShelfHeader(title: "Continue Listening", seeAll: seeAll)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(entries) { entry in KyroPodcastResumeTile(entry: entry) }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

private struct KyroPodcastResumeTile: View {
    let entry: PodcastEntry
    private let size: CGFloat = 156

    var body: some View {
        Button(action: resume) {
            VStack(alignment: .leading, spacing: 4) {
                KyroPodcastEpisodeThumbnail(entry: entry, height: size, square: true)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "play.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(KyroModernStyle.crimson, in: Circle())
                            .padding(8)
                            .accessibilityHidden(true)
                    }
                KyroPodcastStatusProgress(entry: entry)
                Text(entry.episode.title).font(.subheadline.weight(.bold)).lineLimit(2)
                Text(entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
            }
            .frame(width: size, alignment: .leading)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Resumes from your saved position")
    }

    private func resume() {
        KyroPodcastPlayer.shared.play(entry)
    }
}

/// Podcast Settings › Appearance & Discover › Library Layout.
struct KyroPodcastLibraryLayoutSettingsSection: View {
    private let store = KyroPodcastLibraryLayoutStore.shared

    var body: some View {
        let layout = store.layout
        Section {
            ForEach(layout.order) { section in
                HStack {
                    Toggle(section.title, isOn: Binding(get: { !layout.hidden.contains(section) },
                                                        set: { on in store.update { if on { $0.hidden.remove(section) } else { $0.hidden.insert(section) } } }))
                    Button { store.update { $0.move(section, by: -1) } } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(layout.order.first == section)
                        .accessibilityLabel("Move \(section.title) Up")
                    Button { store.update { $0.move(section, by: 1) } } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(layout.order.last == section)
                        .accessibilityLabel("Move \(section.title) Down")
                }
            }
            Button("Reset Library Layout") { store.reset() }.disabled(layout == PodcastLibraryLayout())
        } header: {
            Text("Library Layout")
        } footer: {
            Text("Choose which sections appear above the Library shortcuts and Your Shows.")
        }
        .kyroSettingsRowSurface()
    }
}

enum KyroPodcastLibraryLayoutBackup {
    private struct InvalidValue: Error {}
    static func value(_ layout: PodcastLibraryLayout) -> BackupValue { layout.backupValue }
    static func layout(_ value: BackupValue) -> PodcastLibraryLayout? { PodcastLibraryLayout(backup: value) }

    @MainActor
    static func make(store: KyroPodcastLibraryLayoutStore) -> [BackupSetting] {
        [BackupSetting(id: "podcasts.libraryLayout", group: .podcasts, title: "Podcast Library layout",
                       validate: { layout($0) != nil },
                       read: { value(store.layout) },
                       write: { incoming in
                           guard let restored = layout(incoming) else { throw InvalidValue() }
                           store.update { $0 = restored }
                       },
                       label: { incoming in
                           guard let restored = layout(incoming) else { return "Custom" }
                           return restored == PodcastLibraryLayout() ? "Default" : "\(restored.visible.count) sections shown"
                       })]
    }
}
#endif

#if os(iOS)
// MARK: - Build 153 show page

enum KyroPodcastShowTab: String, CaseIterable, Identifiable {
    case episodes = "Episodes", about = "About", related = "More Like This"
    var id: String { rawValue }
}

struct KyroPodcastShowTabBar: View {
    @Binding var selection: KyroPodcastShowTab
    let showsRelated: Bool

    var body: some View {
        HStack(spacing: 22) {
            ForEach(KyroPodcastShowTab.allCases.filter { $0 != .related || showsRelated }) { tab in
                let selected = tab == selection
                Button { selection = tab } label: {
                    VStack(spacing: 6) {
                        Text(tab.rawValue).font(.headline)
                            .foregroundStyle(selected ? .white : KyroModernStyle.secondary)
                        Capsule().fill(selected ? KyroModernStyle.crimson : .clear).frame(height: 3)
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .onChange(of: showsRelated) { _, shows in if !shows, selection == .related { selection = .episodes } }
    }
}

/// Episode artwork at its natural shape: square stays square, a landscape
/// thumbnail stays landscape (up to 16:9), portrait is cropped to square.
/// Falls back to the show's artwork, then the Kyro placeholder.
struct KyroPodcastEpisodeThumbnail: View {
    let entry: PodcastEntry
    var height: CGFloat = 64
    var square = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        if let url = entry.episode.artwork, url != entry.showArtwork {
            let decodeSize = square ? height * 2 : height * 16 / 9
            LazyImage(request: PosterImageCache.displayRequest(url: url, pointSize: CGSize(width: decodeSize, height: decodeSize), scale: scale)) { state in
                if let image = state.image, let size = state.imageContainer?.image.size, size.height > 0 {
                    let ratio = square ? 1 : KyroPodcastEpisodeThumbnail.ratio(size)
                    image.resizable().scaledToFill().frame(width: height * ratio, height: height).clipped()
                } else if state.error != nil {
                    KyroPodcastArtwork(url: entry.showArtwork, size: height, decodeSize: square ? height * 2 : nil)
                } else {
                    KyroPodcastArtwork(url: nil, size: height)
                }
            }
            .onDisappear(.cancel)
            .clipShape(.rect(cornerRadius: square ? height * 0.11 : 8))
            .accessibilityHidden(true)
        } else {
            KyroPodcastArtwork(url: entry.showArtwork, size: height, decodeSize: square ? height * 2 : nil)
        }
    }

    static func ratio(_ size: CGSize) -> CGFloat { min(max(size.width / size.height, 1), 16 / 9) }
}

enum KyroPodcastRelatedShows {
    /// Cached public candidates only (no request) that share the show's genres.
    @MainActor
    static func candidates(for show: PodcastShow, library: KyroPodcastLibrary) async -> [PodcastRecommendationCandidate] {
        let controls = KyroPodcastRecommendationControls.shared
        controls.loadIfNeeded()
        let pool = (try? await PodcastRecommendationCatalog.shared.snapshot(country: PodcastRegionStore.shared.storefront,
                                                                            allowRefresh: false))?.candidates ?? []
        return PodcastLibraryShelves.related(pool: pool, show: show, subscribed: library.shows, dismissed: controls.dismissed)
    }
}
#endif
