#if os(iOS)
import Observation
import SwiftUI

// Build 143: a native episode details page. Opening it never starts playback,
// never changes listening progress and never touches the playing episode.
// Every episode list opens it from the row body; the separate Play button
// keeps playing directly.

/// A page's own way of opening details. Every instance compares equal, so
/// setting it again never redraws the rows.
struct KyroPodcastEpisodeOpener: Equatable {
    let open: (PodcastEntry) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    /// Set by a page whose rows can disappear while their details are open.
    @Entry var kyroPodcastEpisodeOpener: KyroPodcastEpisodeOpener? = nil
}

/// Wraps an episode row's body so a tap opens its details.
struct KyroPodcastEpisodeLink<Label: View>: View {
    let entry: PodcastEntry
    @ViewBuilder let label: () -> Label
    @Environment(\.kyroPodcastEpisodeOpener) private var opener

    var body: some View {
        Group {
            if let opener {
                Button { opener.open(entry) } label: { label().contentShape(Rectangle()) }
            } else {
                NavigationLink { KyroPodcastEpisodeDetailPage(entry: entry) } label: { label().contentShape(Rectangle()) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens episode details")
    }
}

/// Play, Pause or Resume for one episode; the only control that starts audio.
struct KyroPodcastPlayButton: View {
    let entry: PodcastEntry
    var size: CGFloat = 34
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        let playing = player.current?.id == entry.id && (player.state == .playing || player.state == .loading)
        Button { playing ? player.pause() : player.play(entry) } label: {
            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size: size))
                .symbolRenderingMode(.palette)
                .foregroundStyle(KyroModernStyle.night, .white)
                .frame(width: max(44, size + 6), height: max(44, size + 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause" : "Play \(entry.episode.title)")
    }
}

/// Download, progress with cancel, retry, or downloaded.
struct KyroPodcastDownloadButton: View {
    let entry: PodcastEntry
    var removable = false
    private let downloads = KyroPodcastDownloads.shared
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        switch downloads.status[entry.id] {
        case .downloading(let fraction):
            Button { downloads.cancel(entry) } label: {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.2), lineWidth: 3)
                    Circle().trim(from: 0, to: fraction ?? 0.1).stroke(KyroPodcastPalette.accent, lineWidth: 3).rotationEffect(.degrees(-90))
                    Image(systemName: "stop.fill").font(.system(size: 9))
                }
                .frame(width: 26, height: 26).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain).accessibilityLabel("Cancel Download")
        case .failed:
            Button { downloads.start(entry, wifiOnly: library.preferences.wifiOnly) } label: {
                Image(systemName: "exclamationmark.arrow.circlepath").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain).accessibilityLabel("Retry Download")
        case nil:
            if downloads.hasDownload(entry) {
                if removable {
                    Button(role: .destructive) { downloads.remove(entry) } label: {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(KyroPodcastPalette.accent).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Remove Download")
                } else {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(KyroPodcastPalette.accent)
                        .frame(width: 44, height: 44).accessibilityLabel("Downloaded")
                }
            } else {
                Button { downloads.start(entry, wifiOnly: library.preferences.wifiOnly) } label: {
                    Image(systemName: "arrow.down.circle").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel("Download Episode")
            }
        }
    }
}

struct KyroPodcastEpisodeDetailPage: View {
    let entry: PodcastEntry
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @State private var chapters: [PodcastFeedService.Chapters.Chapter] = []
    @State private var chaptersLoaded = false
    private let player = KyroPodcastPlayer.shared
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                actions
                KyroPodcastStatusProgress(entry: entry)
                notes
                if !chapters.isEmpty { chapterList }
                details
                if let show = parentShow {
                    NavigationLink { KyroPodcastShowView(initialShow: show, needsPageShelf: true) } label: {
                        HStack(spacing: 12) {
                            KyroPodcastArtwork(url: show.artwork, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Open Show").font(.caption).foregroundStyle(KyroModernStyle.secondary)
                                Text(show.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(KyroModernStyle.tertiary)
                        }
                        .padding(12)
                        .background(KyroModernStyle.card(cornerRadius: 14))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .foregroundStyle(.white)
        .tint(KyroModernStyle.crimson)
        .siloPageBackground()
        .environment(\.colorScheme, .dark)
        .navigationTitle("Episode").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    KyroPodcastEpisodeMoreItems(entry: entry)
                    // Build 164: the sidebar from a deeper page, which keeps Back on its edge.
                    Divider()
                    KyroOpenSidebarMenuItem()
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More Episode Actions")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() } }
        .task(id: entry.id) {
            // Build 144: a subscribed show cached before notes kept their
            // formatting is re-read once (IDs and progress are unchanged).
            if let show = parentShow, library.isSubscribed(show), library.notesOutdated(show.id) {
                try? await library.refresh(show)
            }
            // One bounded request, only when the feed declares chapters.
            guard !chaptersLoaded, let url = entry.episode.chaptersURL else { return }
            chaptersLoaded = true
            chapters = (try? await PodcastFeedService.shared.chapters(at: url)) ?? []
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            KyroPodcastArtwork(url: entry.artwork, size: 116, decodeSize: 232)
                .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.episode.title).font(.title3.weight(.heavy)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let show = parentShow {
                    NavigationLink { KyroPodcastShowView(initialShow: show, needsPageShelf: true) } label: {
                        Text(entry.showTitle).font(.subheadline.weight(.semibold)).foregroundStyle(KyroModernStyle.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the show")
                } else {
                    Text(entry.showTitle).font(.subheadline.weight(.semibold)).foregroundStyle(KyroModernStyle.secondary)
                }
                Text(PodcastEpisodeText.meta(published: entry.episode.published, duration: entry.episode.duration))
                    .font(.footnote).foregroundStyle(KyroModernStyle.tertiary)
                HStack(spacing: 6) {
                    if entry.episode.explicit { Image(systemName: "e.square.fill").accessibilityLabel("Explicit") }
                    KyroPodcastStatusBadge(entry: entry)
                    if library.saved.contains(entry.id) { Label("Saved", systemImage: "bookmark.fill") }
                    if downloads.hasDownload(entry) { Label("Downloaded", systemImage: "arrow.down.circle.fill") }
                }
                .font(.caption).labelStyle(.iconOnly).foregroundStyle(KyroPodcastPalette.accent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var isCurrent: Bool { player.current?.id == entry.id }
    private var isPlaying: Bool { isCurrent && (player.state == .playing || player.state == .loading) }

    private var playTitle: String {
        if isPlaying { return "Pause" }
        if isCurrent { return "Resume" }
        if let progress = library.progress[entry.id], progress.resumable > 0 {
            return progress.duration > 0 ? "Resume · \(PodcastEpisodeText.length(progress.duration - progress.position)) left" : "Resume"
        }
        return "Play Episode"
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button { isPlaying ? player.pause() : player.play(entry) } label: {
                Label(playTitle, systemImage: isPlaying ? "pause.fill" : "play.fill")
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(KyroModernStyle.crimson))
            }
            .buttonStyle(.plain)
            KyroPodcastDownloadButton(entry: entry, removable: true)
                .background(Circle().fill(KyroPodcastPalette.chip))
            Button { library.toggleSaved(entry) } label: {
                Image(systemName: library.saved.contains(entry.id) ? "bookmark.fill" : "bookmark")
                    .frame(width: 44, height: 44).background(Circle().fill(KyroPodcastPalette.chip))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(library.saved.contains(entry.id) ? "Unsave Episode" : "Save Episode")
            Menu {
                KyroPodcastEpisodeMoreItems(entry: entry)
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.bold))
                    .frame(width: 44, height: 44).background(Circle().fill(KyroPodcastPalette.chip))
            }
            .accessibilityLabel("More Episode Actions")
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("About This Episode").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            // Read the refreshed copy when the feed was just re-read.
            let summary = library.episodes[entry.episode.showID]?.first(where: { $0.id == entry.id })?.summary ?? entry.episode.summary
            let paragraphs = PodcastEpisodeText.paragraphs(summary)
            if paragraphs.isEmpty {
                Text("The publisher didn’t include a description.").foregroundStyle(KyroModernStyle.secondary)
            }
            // Build 144: readable notes. Paragraph and line spacing, Dynamic
            // Type body text, high-contrast underlined links, and long
            // addresses wrap inside the column.
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(paragraphs.prefix(80).enumerated()), id: \.offset) { _, paragraph in
                    Text(Self.styled(paragraph))
                        .font(.body)
                        .lineSpacing(5)
                        .foregroundStyle(Color.white.opacity(0.9))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static let linkColor = Color(red: 1.0, green: 0.66, blue: 0.70)

    static func styled(_ paragraph: String) -> AttributedString {
        var text = PodcastEpisodeText.linked(paragraph)
        for run in text.runs where run.link != nil {
            text[run.range].foregroundColor = linkColor
            text[run.range].underlineStyle = .single
        }
        return text
    }

    private var chapterList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chapters").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            if !isCurrent {
                Text("Play the episode to jump to a chapter.").font(.caption).foregroundStyle(KyroModernStyle.tertiary)
            }
            ForEach(chapters.prefix(200)) { chapter in
                Button { if isCurrent { player.seek(chapter.startTime) } } label: {
                    HStack {
                        Text(chapter.title ?? "Chapter").lineLimit(2)
                        Spacer()
                        Text(KyroModernStyle.time(chapter.startTime)).font(.caption.monospacedDigit()).foregroundStyle(KyroModernStyle.secondary)
                    }
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isCurrent)
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        let rows: [(String, String)] = [
            entry.episode.season.map { ("Season", String($0)) },
            entry.episode.number.map { ("Episode", String($0)) },
            entry.episode.published.map { ("Released", $0.formatted(date: .long, time: .omitted)) },
            entry.episode.duration.flatMap { $0 > 0 ? ("Length", PodcastEpisodeText.length($0)) : nil }
        ].compactMap { $0 }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.0).foregroundStyle(KyroModernStyle.secondary)
                        Spacer()
                        Text(row.1)
                    }
                    .font(.subheadline)
                }
            }
            .padding(14)
            .background(KyroModernStyle.card(cornerRadius: 14))
        }
    }

    private var parentShow: PodcastShow? { library.show(for: entry.episode.showID) }
}

/// Episode management without playback: queue, playlists, played state,
/// share and the parent show.
struct KyroPodcastEpisodeMoreItems: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared
    private let downloads = KyroPodcastDownloads.shared

    var body: some View {
        KyroPodcastQueueMenuItems(entry: entry)
        Button(library.isDone(entry) ? "Mark Unplayed" : "Mark Played", systemImage: "checkmark.circle") {
            library.mark(entry, played: !library.isDone(entry))
        }
        if !library.isDone(entry), library.shows.contains(where: { $0.id == entry.episode.showID }) {
            Button("Mark Caught Up", systemImage: "arrow.uturn.forward.circle") { library.setMark([entry], source: .caughtUp) }
        }
        Button(library.saved.contains(entry.id) ? "Unsave Episode" : "Save Episode", systemImage: "bookmark") {
            library.toggleSaved(entry)
        }
        if case .downloading = downloads.status[entry.id] {
            Button("Cancel Download", systemImage: "xmark.circle") { downloads.cancel(entry) }
        } else if downloads.hasDownload(entry) {
            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove(entry) }
        } else {
            Button("Download Episode", systemImage: "arrow.down.circle") { downloads.start(entry, wifiOnly: library.preferences.wifiOnly) }
        }
        if let link = PodcastAddress.url(entry.episode.media.absoluteString) {
            ShareLink(item: link, subject: Text(entry.episode.title), message: Text("\(entry.episode.title) — \(entry.showTitle)")) {
                Label("Share Episode", systemImage: "square.and.arrow.up")
            }
        }
    }
}
#endif
