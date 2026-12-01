#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

// Build 161: listening status that is separate from playback progress.
//
// People who listen elsewhere need Kyro to stop treating every historical
// episode as unheard. Status changes made by hand live in this ledger, never
// in playback progress or the activity database, so they can't create
// listening time, history rows or completions.
//
// Large catalogs: whole-show changes are one watermark per show ("everything
// published up to this date"), not one row per episode. Per-episode overrides
// exist only for episodes changed one at a time or by multi-select.
//
// External tracking (for example a future history-sync service) can map onto
// `PodcastMarkSource` and the `at` timestamps; nothing here assumes Kyro is
// the only place listening happens.

/// Why an episode is considered done, or explicitly not.
enum PodcastMarkSource: String, Codable, Sendable {
    /// Marked played by hand (in Kyro, or imported from elsewhere later).
    case played
    /// Marked caught up: not listened to, and no longer waiting.
    case caughtUp
    /// Explicitly unplayed; beats a show watermark.
    case unplayed
}

struct PodcastEpisodeMark: Codable, Equatable, Sendable {
    var source: PodcastMarkSource
    var at: Date
}

/// Everything in a show published at or before `through` takes `source`.
/// `undated` also covers episodes with no publish date (whole-show marks).
struct PodcastShowWatermark: Codable, Equatable, Sendable {
    var through: Date
    var source: PodcastMarkSource
    var undated: Bool
    var at: Date
}

/// The choice offered when following a show.
enum PodcastFollowStart: String, Codable, CaseIterable, Identifiable, Sendable {
    case newOnly, latest, beginning
    var id: String { rawValue }

    var title: String {
        switch self {
        case .newOnly: "Only New Episodes"
        case .latest: "Start with the Latest Episode"
        case .beginning: "Start from the Beginning"
        }
    }

    var detail: String {
        switch self {
        case .newOnly: "Existing episodes are marked caught up."
        case .latest: "The newest episode stays unplayed; older ones are caught up."
        case .beginning: "Every existing episode stays unplayed."
        }
    }
}

struct PodcastFollow: Codable, Equatable, Sendable {
    var start: PodcastFollowStart
    var at: Date
    /// `.latest` chosen before the feed was loaded; resolved on first feed.
    var pending = false
}

/// What every list, badge, count and filter shows for one episode.
enum PodcastListeningKind: String, Equatable, Sendable, CaseIterable {
    /// Released after following and never started.
    case new
    /// Historical, never started.
    case unplayed
    case inProgress
    /// Marked played by hand.
    case markedPlayed
    /// Finished through playback in Kyro.
    case completed
    case caughtUp

    /// Done for counts, New and Unplayed filters.
    var isDone: Bool { self == .markedPlayed || self == .completed || self == .caughtUp }
}

struct PodcastListeningLedger: Codable, Equatable, Sendable {
    static let maxEpisodeMarks = 20_000

    var version = 1
    var episodes: [String: PodcastEpisodeMark] = [:]
    var shows: [String: PodcastShowWatermark] = [:]
    var follows: [String: PodcastFollow] = [:]

    static func showID(of episodeID: String) -> Substring? {
        guard let colon = episodeID.firstIndex(of: ":") else { return nil }
        return episodeID[..<colon]
    }

    /// Resolution order: real playback first (completion, then a saved
    /// position), then a per-episode mark, then the show watermark, then New.
    /// In-progress positions are never hidden by a mark.
    func kind(id: String, showID: String, published: Date?, progress: PodcastProgress?, isNew: Bool) -> PodcastListeningKind {
        let mark = episodes[id]
        if progress?.played == true {
            switch mark?.source {
            case .played: return .markedPlayed
            case .caughtUp: return .caughtUp
            default: return .completed
            }
        }
        if (progress?.resumable ?? 0) > 0 { return .inProgress }
        switch mark?.source {
        case .played: return .markedPlayed
        case .caughtUp: return .caughtUp
        case .unplayed: return isNew ? .new : .unplayed
        case nil: break
        }
        if let line = shows[showID], line.source != .unplayed, covers(line, published: published) {
            return line.source == .played ? .markedPlayed : .caughtUp
        }
        return isNew ? .new : .unplayed
    }

    private func covers(_ line: PodcastShowWatermark, published: Date?) -> Bool {
        guard let published else { return line.undated }
        return published <= line.through
    }

    // MARK: Changes

    mutating func setEpisodes(_ ids: some Sequence<String>, source: PodcastMarkSource?, at: Date) {
        for id in ids {
            if let source { episodes[id] = .init(source: source, at: at) } else { episodes[id] = nil }
        }
        trim()
    }

    /// Whole show: replaces its watermark and drops per-episode marks it covers.
    /// `cached` is the show's known episodes with publish dates; marks for
    /// episodes no longer cached are judged as undated.
    mutating func setShow(_ showID: String, source: PodcastMarkSource, through: Date, undated: Bool, at: Date,
                          cached: [String: Date?]) {
        let prefix = showID + ":"
        func isCovered(_ id: String) -> Bool {
            guard let date = cached[id] ?? nil else { return undated }
            return date <= through
        }
        for id in episodes.keys where id.hasPrefix(prefix) && isCovered(id) { episodes[id] = nil }
        if let line = shows[showID], !undated, line.through > through {
            // A date inside a wider watermark never shrinks it: the covered
            // cached episodes get their own marks instead.
            if line.source != source {
                for id in cached.keys where isCovered(id) { episodes[id] = .init(source: source, at: at) }
            }
        } else if source == .unplayed {
            shows[showID] = nil
        } else {
            let keepUndated = shows[showID].map { $0.undated && $0.source == source } ?? false
            shows[showID] = .init(through: through, source: source, undated: undated || keepUndated, at: at)
        }
        trim()
    }

    mutating func forget(show showID: String) {
        let prefix = showID + ":"
        episodes = episodes.filter { !$0.key.hasPrefix(prefix) }
        shows[showID] = nil
        follows[showID] = nil
    }

    /// Keeps the newest per-episode marks if a very large selection overflows.
    private mutating func trim() {
        guard episodes.count > Self.maxEpisodeMarks else { return }
        let keep = episodes.sorted { $0.value.at > $1.value.at }.prefix(Self.maxEpisodeMarks)
        episodes = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }

    /// Following: `.newOnly` covers everything that exists, dated or not.
    /// `.latest` needs the newest date; without one it waits for the feed.
    mutating func follow(_ showID: String, start: PodcastFollowStart, latest: Date?, now: Date) {
        forget(show: showID)
        var record = PodcastFollow(start: start, at: now)
        switch start {
        case .newOnly:
            shows[showID] = .init(through: now, source: .caughtUp, undated: true, at: now)
        case .latest:
            if let latest { shows[showID] = .init(through: latest.addingTimeInterval(-1), source: .caughtUp, undated: true, at: now) }
            else { record.pending = true }
        case .beginning:
            break
        }
        follows[showID] = record
    }

    /// Called when a show's episodes arrive. Returns true when it changed.
    mutating func resolvePending(_ showID: String, latest: Date?) -> Bool {
        guard follows[showID]?.pending == true, let latest else { return false }
        follows[showID]?.pending = false
        shows[showID] = .init(through: latest.addingTimeInterval(-1), source: .caughtUp, undated: true,
                              at: follows[showID]?.at ?? latest)
        return true
    }
}

/// Counts for a show's episodes, from one pass.
struct PodcastListeningCounts: Equatable, Sendable {
    var counts: [PodcastListeningKind: Int] = [:]
    subscript(_ kind: PodcastListeningKind) -> Int { counts[kind, default: 0] }
    var waiting: Int { self[.new] + self[.unplayed] }
}

/// Build 161: the "podcasts.listeningStatus" Settings Backup entry. Rows use
/// portable show IDs (public feed fingerprints) and carry no titles or
/// addresses; private feeds never leave the device.
enum PodcastListeningBackup {

    /// Keys are portable show IDs (feed fingerprints).
    static func value(_ ledger: PodcastListeningLedger, shows: [PodcastShow]) -> BackupValue {
        var identities: [String: String] = [:]
        for show in shows {
            guard let feed = show.portableFeed, PodcastAddress.portable(feed) else { continue }
            identities[show.id] = PodcastAddress.fingerprint(feed.absoluteString)
        }
        func code(_ source: PodcastMarkSource) -> String {
            switch source { case .played: "p"; case .caughtUp: "c"; case .unplayed: "u" }
        }
        let showRows: [BackupValue] = shows.compactMap { show in
            guard let id = identities[show.id] else { return nil }
            let line = ledger.shows[show.id], follow = ledger.follows[show.id]
            guard line != nil || follow != nil else { return nil }
            return .string([id, line.map { code($0.source) } ?? "-", line.map { String(Int($0.through.timeIntervalSince1970)) } ?? "0",
                            line?.undated == true ? "1" : "0", follow?.start.rawValue ?? "-"].joined(separator: "|"))
        }
        let episodeRows: [BackupValue] = ledger.episodes.sorted { $0.value.at > $1.value.at }.compactMap { key, mark in
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let show = identities[String(parts[0])], isHash(parts[1]) else { return nil }
            return .string(show + ":" + parts[1] + "|" + code(mark.source))
        }
        return .record(["shows": pages(Array(showRows.prefix(150))), "episodes": pages(Array(episodeRows.prefix(256)))])
    }

    static func decode(_ value: BackupValue, now: Date = Date()) -> PodcastListeningLedger? {
        guard case .record(let fields) = value, fields.count == 2,
              let shows = strings(fields["shows"], maximum: 150),
              let episodes = strings(fields["episodes"], maximum: 256) else { return nil }
        func source(_ text: Substring) -> PodcastMarkSource? {
            switch text { case "p": .played; case "c": .caughtUp; case "u": .unplayed; default: nil }
        }
        var ledger = PodcastListeningLedger()
        for row in shows {
            let parts = row.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 5, isHash(parts[0]), let seconds = Int(parts[2]), (0...4_102_444_800).contains(seconds),
                  ["0", "1"].contains(parts[3]) else { return nil }
            let id = String(parts[0])
            if parts[1] != "-" {
                guard let mark = source(parts[1]), mark != .unplayed else { return nil }
                ledger.shows[id] = .init(through: Date(timeIntervalSince1970: TimeInterval(seconds)), source: mark,
                                         undated: parts[3] == "1", at: now)
            }
            if parts[4] != "-" {
                guard let start = PodcastFollowStart(rawValue: String(parts[4])) else { return nil }
                ledger.follows[id] = .init(start: start, at: now)
            }
        }
        for row in episodes {
            let parts = row.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 2, let mark = source(parts[1]) else { return nil }
            let ids = parts[0].split(separator: ":", maxSplits: 1)
            guard ids.count == 2, isHash(ids[0]), isHash(ids[1]) else { return nil }
            ledger.episodes[String(parts[0])] = .init(source: mark, at: now)
        }
        return ledger
    }

    /// Maps portable show IDs to this device's subscriptions; others are dropped.
    static func local(_ portable: PodcastListeningLedger, shows: [PodcastShow]) -> PodcastListeningLedger {
        var mapping: [String: String] = [:]
        for show in shows {
            for feed in [show.portableFeed, show.feed].compactMap({ $0 }) {
                mapping[PodcastAddress.fingerprint(feed.absoluteString)] = mapping[PodcastAddress.fingerprint(feed.absoluteString)] ?? show.id
            }
        }
        var result = PodcastListeningLedger()
        for (id, line) in portable.shows { if let local = mapping[id] { result.shows[local] = line } }
        for (id, follow) in portable.follows { if let local = mapping[id] { result.follows[local] = follow } }
        for (key, mark) in portable.episodes {
            let parts = key.split(separator: ":", maxSplits: 1)
            if parts.count == 2, let local = mapping[String(parts[0])] { result.episodes[local + ":" + parts[1]] = mark }
        }
        return result
    }


    private static func isHash(_ text: Substring) -> Bool {
        text.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func pages(_ values: [BackupValue]) -> BackupValue {
        .array(stride(from: 0, to: values.count, by: 64).map { .array(Array(values[$0..<min($0 + 64, values.count)])) })
    }

    private static func strings(_ value: BackupValue?, maximum: Int) -> [String]? {
        guard case .array(let pages) = value, pages.count <= 4 else { return nil }
        var result: [String] = []
        for page in pages {
            guard case .array(let values) = page, values.count <= 64 else { return nil }
            for value in values {
                guard case .string(let text) = value, !SettingsBackupSafety.isSuspiciousValue(value) else { return nil }
                result.append(text)
            }
        }
        return result.count <= maximum ? result : nil
    }
}
#endif

#if os(iOS)
import SwiftUI

/// Build 161: a show's listening-status actions, beside Sort and Filter.
struct KyroPodcastListeningStatusMenu: View {
    @Binding var pending: PodcastMarkSource?
    @Binding var beforeDate: Bool
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    @State private var isPresented = false
    @State private var afterDismiss: (() -> Void)?

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "checklist").font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(KyroPodcastPalette.chip))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Listening Status")
        .popover(isPresented: $isPresented) {
            KyroPopupOptions {
                option("Select Episodes", icon: "checkmark.circle") { selection = []; selecting = true }
                Divider()
                option(Self.confirmTitle(.played), icon: "checkmark.circle.fill") { pending = .played }
                option(Self.confirmTitle(.caughtUp), icon: "arrow.uturn.forward.circle") { pending = .caughtUp }
                option(Self.confirmTitle(.unplayed), icon: "circle") { pending = .unplayed }
                option("Mark Episodes Before a Date…", icon: "calendar") { beforeDate = true }
            }
            .onDisappear {
                let action = afterDismiss
                afterDismiss = nil
                action?()
            }
        }
    }

    private func option(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            afterDismiss = action
            isPresented = false
        } label: {
            KyroPopupOptionLabel(title: title, icon: icon)
        }
    }

    static func confirmTitle(_ source: PodcastMarkSource) -> String {
        switch source {
        case .played: "Mark All as Played"
        case .caughtUp: "Mark All as Caught Up"
        case .unplayed: "Mark All as Unplayed"
        }
    }

    static func confirmMessage(_ source: PodcastMarkSource) -> String {
        switch source {
        case .played: "Every episode, including older ones not shown, is marked played. In-progress episodes keep their place. No listening time is added."
        case .caughtUp: "Every existing episode stops counting as new or unplayed. Only episodes released later will appear as new. In-progress episodes keep their place."
        case .unplayed: "Played and caught-up episodes become unplayed. Finished episodes start over; in-progress episodes keep their place. Listening history and statistics are unchanged."
        }
    }
}

struct KyroPodcastMarkBeforeDateSheet: View {
    let show: PodcastShow
    @State private var date = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @State private var source = PodcastMarkSource.caughtUp
    @Environment(\.dismiss) private var dismiss
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Released Before", selection: $date, in: ...Date(), displayedComponents: .date)
                Picker("Mark As", selection: $source) {
                    Text("Caught Up").tag(PodcastMarkSource.caughtUp)
                    Text("Played").tag(PodcastMarkSource.played)
                    Text("Unplayed").tag(PodcastMarkSource.unplayed)
                }
                Section {
                    let start = Calendar.current.startOfDay(for: date)
                    let count = library.entries(for: show).filter { ($0.episode.published ?? .distantFuture) < start }.count
                    Text("\(count) cached \(count == 1 ? "episode" : "episodes") released before \(start.formatted(date: .abbreviated, time: .omitted)). Older episodes not yet loaded are included. In-progress episodes keep their place.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Mark Before a Date").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mark") {
                        let start = Calendar.current.startOfDay(for: date)
                        library.markShow(show, source: source, before: start.addingTimeInterval(-1))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Select-mode actions for the visible episodes.
struct KyroPodcastSelectionBar: View {
    let shown: [PodcastEntry]
    @Binding var selection: Set<String>
    @Binding var selecting: Bool
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        let chosen = shown.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(chosen.count) Selected").font(.headline)
                Spacer()
                Button(chosen.count == shown.count ? "Select None" : "Select All") {
                    selection = chosen.count == shown.count ? [] : Set(shown.map(\.id))
                }
                Button("Done") { selecting = false; selection = [] }.fontWeight(.semibold)
            }
            HStack(spacing: 8) {
                action("Played", "checkmark.circle.fill", .played, chosen)
                action("Caught Up", "arrow.uturn.forward.circle", .caughtUp, chosen)
                action("Unplayed", "circle", .unplayed, chosen)
            }
        }
        .padding(12)
        .background(KyroModernStyle.card(cornerRadius: 14))
    }

    private func action(_ title: String, _ symbol: String, _ source: PodcastMarkSource, _ chosen: [PodcastEntry]) -> some View {
        Button {
            library.setMark(chosen, source: source)
            selection = []
        } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Capsule().fill(KyroPodcastPalette.chip))
        }
        .buttonStyle(.plain)
        .disabled(chosen.isEmpty)
        .opacity(chosen.isEmpty ? 0.5 : 1)
        .accessibilityLabel("Mark Selected as \(title)")
    }
}

struct KyroPodcastSelectableEpisodeRow: View {
    let entry: PodcastEntry
    @Binding var selection: Set<String>

    var body: some View {
        let selected = selection.contains(entry.id)
        Button {
            if selected { selection.remove(entry.id) } else { selection.insert(entry.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(selected ? KyroModernStyle.crimson : KyroModernStyle.tertiary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        KyroPodcastStatusBadge(entry: entry)
                        Text(PodcastEpisodeText.meta(published: entry.episode.published, duration: entry.episode.duration))
                    }
                    .font(.caption).foregroundStyle(KyroModernStyle.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Settings: one confirmation-gated action across every subscription.
struct KyroPodcastCatchUpAllRow: View {
    @State private var confirming = false
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        Button("Mark All Podcasts as Caught Up", systemImage: "arrow.uturn.forward.circle") { confirming = true }
            .disabled(library.shows.isEmpty)
            .kyroPopupConfirmation("Mark All Podcasts as Caught Up?", isPresented: $confirming,
                message: "Every existing episode in every followed show stops counting as new or unplayed. In-progress episodes keep their place. Listening history and statistics are unchanged. Use Mark All as Unplayed on a show to undo.",
                confirm: "Mark \(library.shows.count) \(library.shows.count == 1 ? "Podcast" : "Podcasts") Caught Up") {
                library.markShows(library.shows, source: .caughtUp)
                KyroPodcastPlaylists.shared.markSeen(library.shows.map(\.id))
            }
    }
}
#endif
