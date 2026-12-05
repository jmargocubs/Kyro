#if os(tvOS)
import SwiftUI

/// One channel's program history: pick a day, pick a program, watch it. The multi-channel guide is a
/// separate overlay.
struct TVArchiveBrowser: View {
    let channel: LiveTVChannel
    let service: LiveTVService
    let isReplay: Bool
    /// Starts a program. Returns why it could not start, or nil once it has.
    let onPlay: (LiveTVProgrammeTimeline.Entry) -> String?
    let onReturnToLive: () -> Void

    private enum Focus: Hashable {
        case live
        case day(Date)
        case program(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var days: [LiveTVProgrammeTimeline.Day] = []
    @State private var selectedDay: Date?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var notice: String?
    @FocusState private var focus: Focus?

    private var entries: [LiveTVProgrammeTimeline.Entry] { days.first { $0.id == selectedDay }?.entries ?? [] }

    var body: some View {
        HStack(alignment: .top, spacing: 70) {
            sidebar.frame(width: 440)
            programs
        }
        .padding(.leading, TVScreenLayout.overscan.leading)
        .padding(.top, TVScreenLayout.overscan.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LinearGradient(colors: [KyroTheme.background.opacity(0.98), KyroTheme.background.opacity(0.92)],
                                   startPoint: .leading, endPoint: .trailing))
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .onExitCommand { dismiss() }
        .task { await load() }
        .preferredColorScheme(.dark)
    }

    // MARK: Channel and days

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 26) {
            LiveTVChannelLogo(channel: channel, size: CGSize(width: 220, height: 120), placeholderStyle: .clear)
                .padding(20)
                .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(channel.name).font(.system(size: 40, weight: .bold)).lineLimit(2)
                Text("Earlier Programs").font(.siloBody).foregroundStyle(KyroTheme.textSecondary)
            }
            Button {
                if isReplay { onReturnToLive() }
                dismiss()
            } label: {
                Label(isReplay ? "Return to Live" : "Back to Live", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 28, weight: .semibold))
            }
            .buttonStyle(TVKyroRowStyle())
            .focused($focus, equals: .live)

            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(days) { day in
                        Button {
                            selectedDay = day.id
                            notice = nil
                        } label: {
                            HStack {
                                Text(day.title).font(.system(size: 28, weight: .semibold))
                                Spacer(minLength: 0)
                                if day.id == selectedDay { Image(systemName: "chevron.right").font(.system(size: 22, weight: .bold)) }
                            }
                        }
                        .buttonStyle(TVKyroRowStyle(minHeight: 70, isSelected: day.id == selectedDay))
                        .focused($focus, equals: .day(day.id))
                        .accessibilityAddTraits(day.id == selectedDay ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .padding(.bottom, TVScreenLayout.overscan.bottom)
            }
            .padding(.horizontal, -14)
        }
        .focusSection()
    }

    // MARK: Programs

    @ViewBuilder
    private var programs: some View {
        if isLoading, days.isEmpty {
            ProgressView("Loading earlier programs").controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if days.isEmpty {
            VStack(spacing: 16) {
                Text("No earlier programs").font(.siloHeadline)
                Text(loadFailed ? "Your provider didn’t send this channel’s history. Try again in a few minutes."
                     : "Your provider hasn’t listed any for this channel.")
                    .font(.siloBody).foregroundStyle(KyroTheme.textSecondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    Text(notice ?? days.first { $0.id == selectedDay }?.title ?? "")
                        .font(.siloHeadline)
                        .foregroundStyle(notice == nil ? .white : KyroTheme.accentInk)
                        .padding(.bottom, 8)
                    ForEach(entries) { entry in
                        Button { play(entry) } label: { TVArchiveProgramRow(entry: entry) }
                            .buttonStyle(TVKyroRowStyle(minHeight: 118))
                            .focused($focus, equals: .program(entry.id))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, TVScreenLayout.overscan.bottom + 30)
            }
            .padding(.trailing, TVScreenLayout.overscan.trailing - 24)
            .focusSection()
            // A new day starts at its top.
            .id(selectedDay)
        }
    }

    private func play(_ entry: LiveTVProgrammeTimeline.Entry) {
        if let reason = onPlay(entry) { notice = reason } else { dismiss() }
    }

    // MARK: Data

    private func load() async {
        show(archive: [])
        let result = await service.archive.listings(for: channel, support: channel.archive)
        guard !Task.isCancelled else { return }
        loadFailed = result?.failed ?? true
        isLoading = false
        show(archive: result?.listings ?? [])
        if focus == nil || focus == .live, let first = entries.first(where: \.isPlayable) ?? entries.first {
            focus = .program(first.id)
        }
    }

    /// Keeps the chosen day when the provider's listing arrives behind the guide's.
    private func show(archive: [XtreamArchiveListing]) {
        days = TVArchiveHistory.days(channel: channel, guide: guide, archive: archive,
                                     panelZoneKnown: service.archive.panelZone(for: channel) != nil, now: .now)
        if !days.contains(where: { $0.id == selectedDay }) { selectedDay = days.first?.id }
    }

    private var guide: [EPGProgram] {
        let now = Date.now
        return service.guidePrograms(for: channel, overlapping: DateInterval(
            start: now.addingTimeInterval(-(channel.archive?.retention ?? 0)), end: now))
    }
}

/// What the browser lists: the program on now and those before it, newest first, no further back
/// than the provider keeps them.
enum TVArchiveHistory {
    /// Two weeks of half-hour programs.
    static let maximumEntries = 700

    static func days(channel: LiveTVChannel, guide: [EPGProgram], archive: [XtreamArchiveListing],
                     panelZoneKnown: Bool, now: Date, calendar: Calendar = .current) -> [LiveTVProgrammeTimeline.Day] {
        let earliest = now.addingTimeInterval(-(channel.archive?.retention ?? 0))
        let timeline = LiveTVProgrammeTimeline.make(guide: guide, archive: archive, support: channel.archive,
                                                    panelZoneKnown: panelZoneKnown, now: now, limit: maximumEntries)
        let history = LiveTVProgrammeTimeline(entries: timeline.entries.filter { $0.phase != .upcoming && $0.end > earliest })
        return history.portraitSections(now: now, calendar: calendar, maximumUpcoming: 0)
    }
}

private struct TVArchiveProgramRow: View {
    let entry: LiveTVProgrammeTimeline.Entry

    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.start, style: .time).font(.system(size: 28, weight: .bold))
                Text(Duration.seconds(entry.end.timeIntervalSince(entry.start))
                    .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                    .font(.system(size: 24)).opacity(0.7)
            }
            .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title).font(.system(size: 30, weight: .semibold)).lineLimit(1)
                if let text = [entry.subtitle, entry.summary].compactMap(\.self).first(where: { !$0.isEmpty }) {
                    Text(text).font(.system(size: 24)).opacity(0.75).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Label(availability, systemImage: entry.isPlayable ? "play.fill" : "nosign")
                .font(.system(size: 24, weight: .semibold))
                .opacity(entry.isPlayable ? 1 : 0.6)
        }
    }

    private var availability: String {
        guard entry.isPlayable else { return "Not available" }
        return entry.phase == .current ? "Start Over" : "Replay"
    }
}
#endif
