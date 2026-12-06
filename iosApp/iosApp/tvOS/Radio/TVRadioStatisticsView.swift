#if os(tvOS)
import SwiftUI

/// Listening statistics measured on this Apple TV. The iPhone keeps its own; nothing is merged or
/// imported, so nothing is counted twice. Song and artist rankings use only confirmed songs
/// (stream metadata, the guide or the station's own service), never XMPlaylist listings.
struct TVRadioStatisticsPage: View {
    @State private var recorder = KyroRadioActivityRecorder.shared
    @State private var period: PodcastActivityPeriod = .month
    @State private var report: KyroRadioActivityReport?
    @State private var grid: KyroRadioActivityReport?
    @State private var failed = false
    @FocusState private var focus: String?

    private static let periods: [PodcastActivityPeriod] = [.today, .week, .month, .year, .all]

    var body: some View {
        TVRadioPushedPage(focusName: "RadioStatistics") {
            VStack(alignment: .leading, spacing: 28) {
                TVRadioPageHeader(title: "Listening Statistics",
                                  subtitle: "On this Apple TV only. The iPhone keeps its own statistics.")
                HStack(spacing: 16) {
                    ForEach(Self.periods) { value in
                        Button(value.rawValue) { period = value }
                            .buttonStyle(TVKyroChipStyle(isSelected: period == value, fontSize: 25, minHeight: 60))
                            .focused($focus, equals: "period." + value.rawValue)
                    }
                }
                .focusSection()
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            Group {
                if let report {
                    content(report)
                } else if failed {
                    TVRadioStatus(symbol: "exclamationmark.triangle", title: "Statistics couldn’t be read",
                                  message: "Apple TV may have cleared its cache. Listening from now on is counted again.")
                } else {
                    TVRadioStatus(symbol: "chart.bar", title: "Loading…", isLoading: true)
                }
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, "period." + PodcastActivityPeriod.month.rawValue)
        .task(id: TaskKey(period: period, revision: recorder.revision)) { await load() }
    }

    private struct TaskKey: Equatable {
        let period: PodcastActivityPeriod
        let revision: Int
    }

    private func load() async {
        do {
            let next = try await recorder.report(period)
            let all = try await recorder.report(.all)
            guard !Task.isCancelled else { return }
            report = next
            grid = all
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = report == nil
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ report: KyroRadioActivityReport) -> some View {
        if report.seconds <= 0, (grid?.seconds ?? 0) <= 0 {
            TVRadioStatus(symbol: "chart.bar", title: "No listening yet",
                          message: "Time spent playing Radio on this Apple TV appears here.")
        } else {
            VStack(alignment: .leading, spacing: 48) {
                totals(report)
                if let grid { calendar(grid) }
                HStack(alignment: .top, spacing: 60) {
                    ranking("Top Stations", report.stations)
                    ranking("Sources", report.sources)
                    ranking("Genres", report.genres)
                }
                if !report.artists.isEmpty || !report.songs.isEmpty {
                    HStack(alignment: .top, spacing: 60) {
                        ranking("Top Artists", report.artists)
                        ranking("Top Songs", report.songs)
                    }
                }
                Text("Station and source names are stored per day on this Apple TV, in Caches. Song rankings cover the last 90 days and only confirmed songs.")
                    .font(.system(size: 21)).foregroundStyle(KyroTheme.textSecondary)
            }
        }
    }

    private func totals(_ report: KyroRadioActivityReport) -> some View {
        HStack(spacing: 28) {
            tile("Listening", KyroRadioTVText.duration(report.seconds))
            tile("Daily Average", KyroRadioTVText.duration(report.average))
            tile("Current Streak", "\(report.currentStreak) day\(report.currentStreak == 1 ? "" : "s")")
            tile("Longest Streak", "\(report.longestStreak) day\(report.longestStreak == 1 ? "" : "s")")
        }
        .focusSection()
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 22, weight: .medium)).foregroundStyle(KyroTheme.textSecondary)
            Text(value).font(.system(size: 38, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 330, alignment: .leading)
        .padding(24)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .tvReadableRowFocus(cornerRadius: 20)
        .accessibilityElement(children: .combine)
    }

    private func calendar(_ grid: KyroRadioActivityReport) -> some View {
        let weeks = KyroRadioTVText.activityGrid(daily: grid.daily, end: grid.end, weeks: 12, calendar: grid.calendar)
        let maximum = weeks.flatMap { $0 }.compactMap { $0?.seconds }.max() ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            Text("Last 12 Weeks").font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
            HStack(alignment: .top, spacing: 8) {
                ForEach(weeks.indices, id: \.self) { week in
                    VStack(spacing: 8) {
                        ForEach(0..<7, id: \.self) { day in
                            cell(weeks[week][day], maximum: maximum)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Text("Less").font(.system(size: 20)).foregroundStyle(KyroTheme.textSecondary)
                ForEach(0..<5, id: \.self) { level in swatch(level).frame(width: 26, height: 26) }
                Text("More").font(.system(size: 20)).foregroundStyle(KyroTheme.textSecondary)
            }
        }
        .tvReadableRowFocus(cornerRadius: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening calendar for the last 12 weeks")
    }

    @ViewBuilder
    private func cell(_ value: (key: Int, seconds: Double)?, maximum: Double) -> some View {
        if let value {
            swatch(KyroRadioTVText.intensity(value.seconds, maximum: maximum)).frame(width: 34, height: 34)
        } else {
            Color.clear.frame(width: 34, height: 34)
        }
    }

    private func swatch(_ level: Int) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(level == 0 ? Color.white.opacity(0.08) : KyroTheme.accent.opacity(0.25 + 0.1875 * Double(level)))
    }

    private func ranking(_ title: String, _ rows: [KyroRadioActivityReport.Rank]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
            if rows.isEmpty {
                Text("Nothing yet").font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
            }
            ForEach(Array(rows.prefix(5).enumerated()), id: \.element.id) { index, row in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("\(index + 1)").font(.system(size: 23, weight: .bold)).foregroundStyle(KyroTheme.accentInk)
                        .frame(width: 30, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.system(size: 24, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text([row.subtitle, KyroRadioTVText.duration(row.seconds)].compactMap(\.self).joined(separator: " · "))
                            .font(.system(size: 20)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvReadableRowFocus(cornerRadius: 16)
    }
}
#endif
