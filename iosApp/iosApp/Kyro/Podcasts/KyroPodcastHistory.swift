#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation

struct PodcastHistoryFilter {
    enum Status: String, CaseIterable, Identifiable {
        case all = "All statuses", completed = "Listened", partial = "Partially listened"
        var id: Self { self }
    }

    var query = ""
    var showID: String?
    var status = Status.all
    var dates: Range<Date>?

    struct Group: Identifiable {
        let day: Date?
        var entries: [PodcastEntry]
        var id: Date? { day }
    }

    func groups(entries: [PodcastEntry], progress: [String: PodcastProgress], calendar: Calendar,
                date: (String) -> Date?) -> [Group] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups: [Date?: [PodcastEntry]] = [:]
        // Library order is already most-recent-first, including older entries
        // with no dates. Preserve it within each date group.
        for entry in entries {
            guard showID == nil || entry.episode.showID == showID else { continue }
            if !term.isEmpty, !entry.showTitle.localizedStandardContains(term),
               !entry.episode.title.localizedStandardContains(term) { continue }
            let entryDate = date(entry.id)
            if let dates, entryDate.map(dates.contains) != true { continue }
            let state = progress[entry.id]
            if status == .completed, state?.played != true { continue }
            if status == .partial, (state?.resumable ?? 0) <= 0 { continue }
            let day = entryDate.map { calendar.startOfDay(for: $0) }
            groups[day, default: []].append(entry)
        }
        return groups.map { Group(day: $0.key, entries: $0.value) }
            .sorted { ($0.day ?? .distantPast) > ($1.day ?? .distantPast) }
    }
}
#endif

#if os(iOS)
import SwiftUI

struct KyroPodcastHistoryContent: View {
    private enum DateFilter: String, CaseIterable, Identifiable {
        case any = "Any date", today = "Today", week = "This week", month = "This month", custom = "Date range…"
        var id: Self { self }

        func range(now: Date, from: Date, through: Date, calendar: Calendar) -> Range<Date>? {
            switch self {
            case .any: return nil
            case .today: return calendar.dateInterval(of: .day, for: now).map { $0.start..<$0.end }
            case .week: return calendar.dateInterval(of: .weekOfYear, for: now).map { $0.start..<$0.end }
            case .month: return calendar.dateInterval(of: .month, for: now).map { $0.start..<$0.end }
            case .custom:
                let start = calendar.startOfDay(for: min(from, through))
                let last = calendar.startOfDay(for: max(from, through))
                return calendar.date(byAdding: .day, value: 1, to: last).map { start..<$0 }
            }
        }
    }

    let clear: () -> Void
    @State private var query = ""
    @State private var showID: String?
    @State private var status = PodcastHistoryFilter.Status.all
    @State private var dateFilter = DateFilter.any
    @State private var from = Date()
    @State private var through = Date()
    @Environment(\.calendar) private var calendar
    private let library = KyroPodcastLibrary.shared

    var body: some View {
        if library.history.isEmpty {
            ContentUnavailableView("No Listening History", systemImage: "clock.arrow.circlepath",
                                   description: Text("Episodes appear here after you start listening."))
        } else {
            filters
            let groups = PodcastHistoryFilter(query: query, showID: showID, status: status,
                                               dates: dateFilter.range(now: Date(), from: from, through: through, calendar: calendar))
                .groups(entries: library.history, progress: library.progress, calendar: calendar, date: library.historyDate)
            if groups.isEmpty {
                ContentUnavailableView("No Matching Episodes", systemImage: "magnifyingglass",
                                       description: Text("Try another search or clear the filters."))
                Button("Reset Filters") { query = ""; showID = nil; status = .all; dateFilter = .any }
                    .frame(maxWidth: .infinity)
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.entries) { KyroPodcastHistoryRow(entry: $0) }
                } header: {
                    Text(group.day?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year()) ?? "Earlier · date unavailable")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                        .padding(.top, 8)
                }
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            KyroAudioSearchField(hasText: !query.isEmpty, clear: { query = "" }) {
                TextField("Search podcasts or episodes", text: $query)
                    .submitLabel(.search)
            }
            ViewThatFits(in: .horizontal) {
                HStack { datePicker; showPicker; statusPicker; Spacer(minLength: 0); clearMenu }
                VStack(alignment: .leading) { HStack { datePicker; clearMenu }; showPicker; statusPicker }
            }
            .buttonStyle(.bordered)
            .font(.caption.weight(.semibold))
            if dateFilter == .custom {
                DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date)
                DatePicker("Through", selection: $through, in: ...Date(), displayedComponents: .date)
            }
        }
    }

    private var datePicker: some View {
        Menu {
            Picker("Date range", selection: $dateFilter) {
                ForEach(DateFilter.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: { Label(dateFilter.rawValue, systemImage: "calendar") }
        .accessibilityLabel("Date: \(dateFilter.rawValue)")
    }

    private var showOptions: [PodcastEntry] {
        var seen = Set<String>()
        return library.history.filter { seen.insert($0.episode.showID).inserted }
            .sorted { $0.showTitle.localizedStandardCompare($1.showTitle) == .orderedAscending }
    }

    private var showPicker: some View {
        Menu {
            Picker("Podcast", selection: $showID) {
                Text("All podcasts").tag(String?.none)
                ForEach(showOptions) { Text($0.showTitle).tag(Optional($0.episode.showID)) }
            }
        } label: {
            Label(showID == nil ? "All podcasts" : showOptions.first { $0.episode.showID == showID }?.showTitle ?? "Podcast",
                  systemImage: "headphones").lineLimit(1)
        }
    }

    private var statusPicker: some View {
        Menu {
            Picker("Status", selection: $status) {
                ForEach(PodcastHistoryFilter.Status.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: { Label(status.rawValue, systemImage: "line.3.horizontal.decrease") }
    }

    private var clearMenu: some View {
        Menu {
            Button("Clear Listening History", systemImage: "trash", role: .destructive, action: clear)
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("History options")
    }
}

private struct KyroPodcastHistoryRow: View {
    let entry: PodcastEntry
    private let library = KyroPodcastLibrary.shared
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        HStack(spacing: 8) {
            KyroPodcastEpisodeLink(entry: entry) {
                HStack(alignment: .top, spacing: 10) {
                    KyroPodcastArtwork(url: entry.artwork, size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(entry.showTitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        KyroPodcastStatusBadge(entry: entry)
                        KyroPodcastStatusProgress(entry: entry)
                    }
                    Spacer(minLength: 0)
                }
            }
            playbackButton
            Menu {
                Button("Remove from History", systemImage: "trash", role: .destructive) { library.removeHistory(entry.id) }
            } label: {
                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("History options for \(entry.episode.title)")
        }
        .padding(.leading, 12).padding(.vertical, 8)
        .background(KyroModernStyle.card(cornerRadius: 14))
    }

    private var playbackButton: some View {
        let playing = player.current?.id == entry.id && (player.state == .playing || player.state == .loading)
        let resume = (library.progress[entry.id]?.resumable ?? 0) > 0
        return Button {
            if playing { player.pause() } else { player.play(entry) }
        } label: {
            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                .font(.title2).foregroundStyle(.white)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause" : resume ? "Resume \(entry.episode.title)" : "Play \(entry.episode.title)")
        .accessibilityHint(!playing && resume ? "Continues from your saved position" : "")
    }
}
#endif
