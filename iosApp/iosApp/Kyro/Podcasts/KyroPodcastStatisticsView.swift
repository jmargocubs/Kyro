#if os(iOS)
import Charts
import SwiftUI

struct KyroPodcastStatisticsContent: View {
    @State private var period = PodcastActivityPeriod.week
    @State private var report: PodcastActivityReport?
    @State private var failed = false
    @State private var request = 0
    @Environment(\.scenePhase) private var scenePhase
    private let player = KyroPodcastPlayer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Label("ON-DEVICE ACTIVITY", systemImage: "headphones")
                    .font(.caption.weight(.heavy)).tracking(1.6)
                    .foregroundStyle(KyroPodcastPalette.accent)
                Text("Your listening, by the numbers").font(.title2.weight(.bold))
            }
            periodPicker
            if let report {
                KyroPodcastStatisticsReport(report: report)
            } else if failed {
                ContentUnavailableView("Statistics Unavailable", systemImage: "exclamationmark.circle",
                                       description: Text("Kyro couldn’t read the activity on this device."))
                Button("Try Again") { request += 1 }.buttonStyle(.bordered)
            } else {
                ProgressView("Loading listening activity…").frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: Load(period: period, request: request)) {
            report = nil
            failed = false
            KyroPodcastPlayer.shared.flushActivity()
            do {
                let snapshot = try await PodcastActivityStore.shared.report(period)
                if !Task.isCancelled { report = snapshot }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { request += 1 } }
        .onChange(of: player.isShowingNowPlaying) { _, showing in if !showing { request += 1 } }
        .onChange(of: player.state) { old, new in if old == .playing && new != .playing { request += 1 } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            request += 1
        }
        .toolbar {
            Button("Refresh Statistics", systemImage: "arrow.clockwise") { request += 1 }
        }
    }

    private struct Load: Equatable { let period: PodcastActivityPeriod; let request: Int }

    private var periodPicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) { periodButtons }
            ScrollView(.horizontal) { HStack(spacing: 3) { periodButtons } }.scrollIndicators(.hidden)
        }
        .padding(3)
        .background(KyroModernStyle.card(cornerRadius: 11))
        .accessibilityElement(children: .contain).accessibilityLabel("Reporting period")
    }

    private var periodButtons: some View {
        ForEach(PodcastActivityPeriod.allCases) { option in
            Button { period = option } label: {
                Text(option.rawValue).font(.subheadline.weight(.semibold)).fixedSize()
                    .padding(.horizontal, 8).frame(minHeight: 44)
                    .background(period == option ? KyroPodcastPalette.accent : .clear, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(period == option ? .isSelected : [])
        }
    }
}

private struct KyroPodcastStatisticsReport: View {
    let report: PodcastActivityReport
    private var totals: PodcastActivityAmounts { report.totals }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Measured on this device since \(report.since.formatted(date: .abbreviated, time: .omitted)).")
                .font(.footnote).foregroundStyle(KyroModernStyle.secondary)
            if totals.elapsed == 0, report.completed == 0, totals.saved == 0 {
                podcastStatsCard("No activity in this period", symbol: "headphones") {
                    Text("Play an episode to start recording activity, or choose a different period.")
                        .font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
                }
            } else {
                overview
                if !report.daily.isEmpty {
                    KyroPodcastActivityChart(report: report)
                    KyroPodcastActivityHeatmap(report: report)
                    KyroPodcastStatisticsRanks(title: "Top podcasts", symbol: "headphones", ranks: report.topShows)
                    KyroPodcastStatisticsRanks(title: "Top episodes", symbol: "waveform", ranks: report.topEpisodes)
                }
            }
            streaks
            savings
        }
    }

    private var overview: some View {
        podcastStatsCard("Listening overview", symbol: "headphones") {
            Text(podcastActivityDuration(totals.elapsed))
                .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                .accessibilityLabel("\(podcastActivityDuration(totals.elapsed)) actually listened")
            Text("Actual listening time").font(.subheadline).foregroundStyle(KyroModernStyle.secondary)
            Divider().overlay(Color.white.opacity(0.1))
            LabeledContent("Media played", value: podcastActivityDuration(totals.media))
            LabeledContent("Episodes completed", value: report.completed.formatted())
            LabeledContent("Unique podcasts", value: report.shows.formatted())
            LabeledContent("Daily average", value: podcastActivityDuration(report.average))
            Text("Media played excludes skips. Averages include days with no listening since recording began. Completions count unique episodes finished through playback.")
                .font(.caption).foregroundStyle(KyroModernStyle.secondary)
        }
    }

    private var streaks: some View {
        podcastStatsCard("Listening streaks", symbol: "flame.fill") {
            Text("All time · consecutive days with measured listening")
                .font(.caption).foregroundStyle(KyroModernStyle.secondary)
            LabeledContent("Current", value: "\(report.currentStreak) \(report.currentStreak == 1 ? "day" : "days")")
            LabeledContent("Longest", value: "\(report.longestStreak) \(report.longestStreak == 1 ? "day" : "days")")
        }
    }

    private var savings: some View {
        podcastStatsCard("Time saved", symbol: "bolt.fill") {
            LabeledContent("Combined total", value: podcastActivityDuration(totals.saved)).fontWeight(.semibold)
            Divider().overlay(Color.white.opacity(0.1))
            LabeledContent("Trim Silence", value: podcastActivityDuration(totals.silence))
            LabeledContent("Speed above 1×", value: podcastActivityDuration(totals.speed))
            LabeledContent("Advertisement skipping", value: podcastActivityDuration(totals.ad))
            LabeledContent("Intro skipping", value: podcastActivityDuration(totals.intro))
            LabeledContent("Outro skipping", value: podcastActivityDuration(totals.outro))
            Text("Skip and silence savings use your playback speed. Undo removes the skipped time from the original day.")
                .font(.caption).foregroundStyle(KyroModernStyle.secondary)
        }
    }
}

private struct KyroPodcastActivityChart: View {
    let report: PodcastActivityReport
    private struct Bar: Identifiable { let id: Date; var seconds: Double }

    private var bucket: Calendar.Component {
        if report.dayCount <= 32 { return .day }
        return report.dayCount <= 112 ? .weekOfYear : .month
    }

    private var bars: [Bar] {
        let calendar = report.calendar
        let start = calendar.dateInterval(of: bucket, for: report.start)?.start ?? report.start
        var sums: [Date: Double] = [:]
        for (day, value) in report.daily {
            if let date = PodcastActivityDay.date(day, calendar: calendar),
               let interval = calendar.dateInterval(of: bucket, for: date) {
                sums[interval.start, default: 0] += value
            }
        }
        var dates: [Bar] = []
        var date = start
        while date <= report.end {
            dates.append(Bar(id: date, seconds: sums[date, default: 0]))
            guard let next = calendar.date(byAdding: bucket, value: 1, to: date), next > date else { break }
            date = next
        }
        return dates
    }

    var body: some View {
        podcastStatsCard("Listening activity", symbol: "chart.bar.xaxis") {
            let data = bars
            let largest = data.map(\.seconds).max() ?? 0
            let divisor = largest >= 7200 ? 3600.0 : largest >= 60 ? 60.0 : 1.0
            let unit = divisor == 3600 ? "hr" : divisor == 60 ? "min" : "sec"
            Text(bucket == .day ? "Daily listening" : bucket == .month ? "Monthly listening" : "Weekly listening")
                .font(.caption).foregroundStyle(KyroModernStyle.secondary)
            Chart(data) { bar in
                BarMark(x: .value("Date", bar.id, unit: bucket), y: .value("Listening (\(unit))", bar.seconds / divisor))
                    .foregroundStyle(LinearGradient(colors: [KyroPodcastPalette.accent, KyroModernStyle.crimsonDeep],
                                                    startPoint: .top, endPoint: .bottom))
                    .cornerRadius(3)
                    .accessibilityLabel(bar.id.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue(podcastActivityDuration(bar.seconds))
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.13))
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text("\(amount.formatted(.number.precision(.fractionLength(0...1)))) \(unit)")
                                .foregroundStyle(KyroModernStyle.secondary)
                        }
                    }
                }
            }
            .environment(\.calendar, report.calendar)
            .environment(\.timeZone, report.calendar.timeZone)
            .frame(height: 165)
        }
    }
}

private struct KyroPodcastActivityHeatmap: View {
    let report: PodcastActivityReport
    @State private var selected: Date?
    private let cell: CGFloat = 15

    private var weekStarts: [Date] {
        let calendar = report.calendar
        let start = calendar.dateInterval(of: .weekOfYear, for: report.start)?.start ?? report.start
        let weeks = (calendar.dateComponents([.weekOfYear], from: start, to: report.end).weekOfYear ?? 0) + 1
        return (0..<max(0, weeks)).compactMap { calendar.date(byAdding: .weekOfYear, value: $0, to: start) }
    }

    var body: some View {
        podcastStatsCard("Activity calendar", symbol: "calendar") {
            HStack(alignment: .bottom, spacing: 6) {
                weekdayLabels
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .bottom, spacing: 4) {
                        ForEach(weekStarts, id: \.self) { week in weekColumn(week) }
                    }
                }
                .defaultScrollAnchor(.trailing)
                .frame(height: 156)
            }
            HStack {
                Text(selected.map(activityLabel) ?? "Tap a day for listening time")
                Spacer()
                HStack(spacing: 3) {
                    Text("Less")
                    ForEach(0..<5) { level in
                        RoundedRectangle(cornerRadius: 2).fill(color(level)).frame(width: 8, height: 8)
                    }
                    Text("More")
                }
                .accessibilityHidden(true)
            }
            .font(.caption2).foregroundStyle(KyroModernStyle.secondary)
        }
    }

    private var weekdayLabels: some View {
        let calendar = report.calendar
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<7) { index in
                Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
                    .font(.caption2).foregroundStyle(KyroModernStyle.secondary).frame(height: cell)
            }
        }
        .padding(.bottom, 1)
        .accessibilityHidden(true)
    }

    private func weekColumn(_ week: Date) -> some View {
        let calendar = report.calendar
        let weekEnd = calendar.date(byAdding: .day, value: 6, to: week) ?? week
        let startsMonth = calendar.component(.month, from: week) != calendar.component(.month, from: weekEnd)
            || calendar.component(.day, from: week) == 1 || (week <= report.start && weekEnd >= report.start)
        return VStack(spacing: 4) {
            Text(startsMonth ? weekEnd.formatted(.dateTime.month(.abbreviated)) : "")
                .font(.caption2).fixedSize().frame(width: cell, height: 14, alignment: .leading)
                .foregroundStyle(KyroModernStyle.secondary).accessibilityHidden(true)
            ForEach(0..<7) { index in
                if let day = calendar.date(byAdding: .day, value: index, to: week), day >= report.start, day <= report.end {
                    dayCell(day)
                } else {
                    Color.clear.frame(width: cell, height: cell).accessibilityHidden(true)
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let amount = seconds(day)
        let level = amount <= 0 ? 0 : amount < 300 ? 1 : amount < 1800 ? 2 : amount < 3600 ? 3 : 4
        return Button { selected = day } label: {
            RoundedRectangle(cornerRadius: 3).fill(color(level))
                .overlay { if selected == day { RoundedRectangle(cornerRadius: 3).strokeBorder(.white) } }
                .frame(width: cell, height: cell)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activityLabel(day))
        .accessibilityAddTraits(selected == day ? .isSelected : [])
    }

    private func seconds(_ day: Date) -> Double { report.daily[PodcastActivityDay.key(day, calendar: report.calendar)] ?? 0 }
    private func activityLabel(_ day: Date) -> String {
        "\(day.formatted(date: .abbreviated, time: .omitted)): \(podcastActivityDuration(seconds(day)))"
    }
    private func color(_ level: Int) -> Color {
        level == 0 ? .white.opacity(0.11) : KyroPodcastPalette.accent.opacity(0.3 + Double(level - 1) * 0.23)
    }
}

private struct KyroPodcastStatisticsRanks: View {
    let title: String
    let symbol: String
    let ranks: [PodcastActivityReport.Rank]

    var body: some View {
        podcastStatsCard(title, symbol: symbol) {
            ForEach(Array(ranks.enumerated()), id: \.element.id) { index, rank in
                HStack(spacing: 10) {
                    Text("\(index + 1)").font(.caption.weight(.heavy).monospacedDigit())
                        .foregroundStyle(KyroPodcastPalette.accent)
                    KyroPodcastArtwork(url: rank.artwork, size: 42, cachedOnly: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(rank.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if let subtitle = rank.subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(KyroModernStyle.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(podcastActivityDuration(rank.elapsed))
                        .font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(KyroModernStyle.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private func podcastStatsCard<Content: View>(_ title: String, symbol: String,
                                            @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 10) {
        Label(title, systemImage: symbol)
            .font(.headline)
            .foregroundStyle(.white, KyroPodcastPalette.accent)
            .accessibilityAddTraits(.isHeader)
        content()
    }
    .font(.subheadline)
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(KyroModernStyle.card(cornerRadius: 18))
}

private func podcastActivityDuration(_ seconds: Double) -> String {
    if seconds > 0, seconds < 1 { return "<1 sec" }
    let value = Int(max(0, seconds).rounded(.down))
    if value >= 3600 { return "\(value / 3600) hr \(value / 60 % 60) min" }
    if value >= 60 { return "\(value / 60) min \(value % 60) sec" }
    return "\(value) sec"
}

struct KyroPodcastStatisticsSettingsSection: View {
    @State private var confirming = false
    @State private var clearing = false
    @State private var message: String?

    var body: some View {
        Section {
            Button("Clear Listening Statistics", role: .destructive) { confirming = true }
                .disabled(clearing)
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("Listening statistics are stored only on this device and aren’t included in Settings Backup. Clearing statistics removes recorded time, time saved, completions and streaks. It keeps Listening History, progress, subscriptions, downloads, saved episodes and settings.")
        }
        .kyroSettingsRowSurface()
        .confirmationDialog("Clear all listening statistics?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clear Listening Statistics", role: .destructive) {
                clearing = true
                message = nil
                Task {
                    defer { clearing = false }
                    do {
                        try await KyroPodcastPlayer.shared.clearListeningStatistics()
                        message = "Listening statistics cleared."
                    } catch {
                        message = "Kyro couldn’t clear the statistics. Try again."
                    }
                }
            }
        } message: {
            Text("Your listening history, progress and library will stay. This can’t be undone.")
        }
    }
}
#endif
