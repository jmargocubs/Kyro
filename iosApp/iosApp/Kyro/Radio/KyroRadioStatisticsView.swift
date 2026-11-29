#if os(iOS)
import Charts
import SwiftUI

struct KyroRadioStatisticsView: View {
    @State private var period = PodcastActivityPeriod.week
    @State private var report: KyroRadioActivityReport?
    @State private var refresh = 0
    @State private var failed = false
    @Environment(\.nowPlayingShelfCoversPushedPages) private var shelfCoversPushedPages
    @Environment(\.scenePhase) private var scenePhase
    private let activity = KyroRadioActivityRecorder.shared

    private struct Load: Equatable { let period: PodcastActivityPeriod; let revision: Int; let refresh: Int }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Reporting Period", selection: $period) {
                    ForEach(PodcastActivityPeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if activity.persistenceFailed {
                    Label("Recent activity couldn’t be saved.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let report {
                    KyroRadioStatisticsReportView(report: report)
                } else if failed {
                    ContentUnavailableView("Statistics Unavailable", systemImage: "exclamationmark.circle",
                                           description: Text("Kyro couldn’t read the Radio activity on this device."))
                } else {
                    ProgressView("Loading Radio activity…").frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(20)
        }
        .siloPageBackground()
        .navigationTitle("Radio Listening Statistics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            Button("Refresh Statistics", systemImage: "arrow.clockwise") {
                KyroRadioPlayer.shared.updateActivityTrack(checkpoint: true)
                refresh += 1
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shelfCoversPushedPages { KyroRadioPageNowPlayingBar() }
        }
        .onChange(of: period) { report = nil; failed = false }
        .onChange(of: scenePhase) { if scenePhase == .active { refresh += 1 } }
        .task(id: Load(period: period, revision: activity.revision, refresh: refresh)) {
            do {
                let snapshot = try await activity.report(period)
                if !Task.isCancelled { report = snapshot; failed = false }
            } catch {
                if !Task.isCancelled { report = nil; failed = true }
            }
        }
    }
}

private struct KyroRadioStatisticsReportView: View {
    let report: KyroRadioActivityReport

    var body: some View {
        if let since = report.since {
            Text("On this device since \(since.formatted(date: .abbreviated, time: .omitted)). “All Time” covers up to three years of retained activity.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if report.seconds == 0 {
            ContentUnavailableView("No Radio Listening in This Period", systemImage: "radio",
                                   description: Text("Only active playback is measured. Earlier station history does not contain listening time."))
        } else {
            KyroRadioStatisticsCard("Listening Overview", symbol: "headphones") {
                Text(radioDuration(report.seconds)).font(.largeTitle.bold()).monospacedDigit()
                    .accessibilityLabel("\(radioDuration(report.seconds)) actual listening time")
                Text("Actual listening time").foregroundStyle(.secondary)
                LabeledContent("Daily Average", value: radioDuration(report.average))
                Text("The average includes days without listening since recording began.").font(.caption).foregroundStyle(.secondary)
            }
            KyroRadioActivityChart(report: report)
            KyroRadioActivityCalendar(report: report)
            KyroRadioRankCard(title: "Most Listened Stations", symbol: "radio", rows: report.stations)
            KyroRadioRankCard(title: "Most Listened Genres", symbol: "music.note.list", rows: report.genres)
            KyroRadioRankCard(title: "Listening by Music Source", symbol: "antenna.radiowaves.left.and.right", rows: report.sources)
            KyroRadioStatisticsCard("Song and Artist Coverage", symbol: "music.note") {
                if report.verifiedSeconds > 0 {
                    Text("\(radioDuration(report.verifiedSeconds)) with both a verified artist and song. The rest had no retained verified song metadata.")
                } else {
                    Text("No verified artist and song metadata is available for this period. Station listening still counts.")
                }
                Text("Song and artist detail is kept for up to one year.").font(.caption).foregroundStyle(.secondary)
            }
            KyroRadioRankCard(title: "Most Listened Artists", symbol: "person.2", rows: report.artists)
            KyroRadioRankCard(title: "Most Listened Songs", symbol: "music.note", rows: report.songs)
        }
        if report.since != nil {
            KyroRadioStatisticsCard("Listening Streaks", symbol: "flame") {
                Text("Consecutive days with measured listening, across all retained activity.").font(.caption).foregroundStyle(.secondary)
                LabeledContent("Current", value: "\(report.currentStreak) days")
                LabeledContent("Longest", value: "\(report.longestStreak) days")
            }
        }
    }
}

private struct KyroRadioActivityChart: View {
    let report: KyroRadioActivityReport
    private struct Bar: Identifiable { let id: Date; let seconds: Double }
    private var bucket: Calendar.Component {
        let days = report.calendar.dateComponents([.day], from: report.start, to: report.end).day ?? 0
        return days < 32 ? .day : days < 112 ? .weekOfYear : .month
    }

    private var bars: [Bar] {
        let calendar = report.calendar
        var totals: [Date: Double] = [:]
        for (key, duration) in report.daily {
            guard let day = PodcastActivityDay.date(key, calendar: calendar),
                  let start = calendar.dateInterval(of: bucket, for: day)?.start else { continue }
            totals[start, default: 0] += duration
        }
        var bars: [Bar] = []
        var date = calendar.dateInterval(of: bucket, for: report.start)?.start ?? report.start
        while date <= report.end {
            bars.append(.init(id: date, seconds: totals[date, default: 0]))
            guard let next = calendar.date(byAdding: bucket, value: 1, to: date), next > date else { break }
            date = next
        }
        return bars
    }

    var body: some View {
        KyroRadioStatisticsCard("Listening Activity", symbol: "chart.bar.xaxis") {
            let data = bars
            let minutes = (data.map(\.seconds).max() ?? 0) >= 60
            Text(bucket == .day ? "Daily" : bucket == .month ? "Monthly" : "Weekly").foregroundStyle(.secondary)
            Chart(data) { bar in
                BarMark(x: .value("Date", bar.id, unit: bucket),
                        y: .value(minutes ? "Minutes" : "Seconds", bar.seconds / (minutes ? 60 : 1)))
                    .foregroundStyle(KyroTheme.accentInk)
                    .cornerRadius(3)
                    .accessibilityLabel(bar.id.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue(radioDuration(bar.seconds))
            }
            .chartYAxisLabel(minutes ? "Minutes" : "Seconds")
            .environment(\.calendar, report.calendar)
            .environment(\.timeZone, report.calendar.timeZone)
            .frame(height: 150)
        }
    }
}

private struct KyroRadioActivityCalendar: View {
    let report: KyroRadioActivityReport
    @State private var selected: Date?
    private let cell: CGFloat = 16

    private var weeks: [Date] {
        let cal = report.calendar
        let start = cal.dateInterval(of: .weekOfYear, for: report.start)?.start ?? report.start
        let count = (cal.dateComponents([.weekOfYear], from: start, to: report.end).weekOfYear ?? 0) + 1
        return (0..<max(0, count)).compactMap { cal.date(byAdding: .weekOfYear, value: $0, to: start) }
    }

    var body: some View {
        KyroRadioStatisticsCard("Activity Calendar", symbol: "calendar") {
            HStack(alignment: .bottom, spacing: 6) {
                VStack(spacing: 4) {
                    ForEach(0..<7) { index in
                        let calendar = report.calendar
                        Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
                            .font(.caption2).frame(height: cell)
                    }
                }
                .accessibilityHidden(true)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 4) {
                        ForEach(weeks, id: \.self) { week in
                            VStack(spacing: 4) {
                                ForEach(0..<7) { index in
                                    if let date = report.calendar.date(byAdding: .day, value: index, to: week),
                                       date >= report.start, date <= report.end {
                                        day(date)
                                    } else {
                                        Color.clear.frame(width: cell, height: cell).accessibilityHidden(true)
                                    }
                                }
                            }
                        }
                    }
                }
                .defaultScrollAnchor(.trailing)
                .frame(height: cell * 7 + 24)
            }
            if let selected, selected >= report.start, selected <= report.end {
                Text("\(selected.formatted(date: .abbreviated, time: .omitted)): \(radioDuration(seconds(on: selected)))")
            } else {
                Text("Tap a day for listening time. Brighter squares mean more listening.")
            }
        }
    }

    private func seconds(on date: Date) -> Double {
        report.daily[PodcastActivityDay.key(date, calendar: report.calendar), default: 0]
    }

    private func day(_ date: Date) -> some View {
        let time = seconds(on: date)
        return Button { selected = date } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(time == 0 ? Color.secondary.opacity(0.19) : KyroTheme.accentInk.opacity(min(1, 0.3 + time / 5_400)))
                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(selected == date ? Color.primary : .clear) }
                .frame(width: cell, height: cell)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .abbreviated, time: .omitted))
        .accessibilityValue(radioDuration(time))
    }
}

private struct KyroRadioRankCard: View {
    let title: String
    let symbol: String
    let rows: [KyroRadioActivityReport.Rank]

    var body: some View {
        KyroRadioStatisticsCard(title, symbol: symbol) {
            if rows.isEmpty {
                Text("No verified labels in this period.").foregroundStyle(.secondary)
            }
            ForEach(rows.prefix(10)) { row in
                LabeledContent {
                    Text(radioDuration(row.seconds)).monospacedDigit()
                } label: {
                    Text(row.title)
                    if let subtitle = row.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

private struct KyroRadioStatisticsCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, symbol: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
        .font(.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KyroModernStyle.card(cornerRadius: 16))
    }
}

private func radioDuration(_ seconds: Double) -> String {
    if seconds > 0, seconds < 1 { return "<1 sec" }
    let value = Int(max(0, seconds))
    if value >= 3600 { return "\(value / 3600) hr \(value / 60 % 60) min" }
    if value >= 60 { return "\(value / 60) min \(value % 60) sec" }
    return "\(value) sec"
}

struct KyroRadioStatisticsSettingsSection: View {
    @State private var confirming = false
    @State private var resetting = false
    @State private var failed = false

    var body: some View {
        Section {
            NavigationLink("Listening Statistics") { KyroRadioStatisticsView() }
            Button("Reset Radio Statistics", role: .destructive) { confirming = true }.disabled(resetting)
        } header: { Text("Listening Statistics") } footer: {
            Text("Radio activity stays on this device and is not backed up. A reset does not change Podcast statistics, favorites, collections, or listening history.")
        }
        .kyroSettingsRowSurface()
        .confirmationDialog("Reset Radio statistics?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Reset Radio Statistics", role: .destructive, action: reset)
        } message: {
            Text("This permanently removes your measured Radio listening time and rankings.")
        }
        .alert("Couldn’t Reset Radio Statistics", isPresented: $failed) {
            Button("OK", role: .cancel) { }
        }
    }

    private func reset() {
        resetting = true
        Task {
            failed = !(await KyroRadioPlayer.shared.resetListeningStatistics())
            resetting = false
        }
    }
}
#endif
